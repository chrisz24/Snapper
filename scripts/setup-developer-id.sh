#!/bin/bash
# Gets a Developer ID Application certificate onto this machine without Xcode.
#
# Notarization needs a certificate issued by Apple; the self-signed one from `make cert` cannot be
# notarized, only run locally. Xcode normally handles the key/CSR/import dance, but there is no
# Xcode here, so this does it with openssl and `security` in two passes:
#
#   ./scripts/setup-developer-id.sh request              # makes a key and a CSR to upload
#   ./scripts/setup-developer-id.sh import <file.cer>    # imports what Apple gives back
#
# The private key never leaves this machine — Apple only ever sees the CSR — and once imported it
# lives only in the keychain: the key file `request` wrote is deleted.
#
# The identity lives in its own keychain, separate from the self-signed one, so `make cert-remove`
# cannot take the distribution key with it.
set -euo pipefail

# Named by full path and kept OUT of the keychain search list: on macOS 27 a keychain that is in the
# search list at login rejects its own password for the rest of that session. The Makefile and
# release scripts pass it to codesign/productbuild with --keychain instead.
KEYCHAIN="${DIST_KEYCHAIN:-$HOME/Library/Keychains/developer-id.keychain-db}"
SIGN_DIR="$HOME/Library/Application Support/com.zikopoulos.snapper/distribution"
PWFILE="$SIGN_DIR/keychain-password"

# Two certificates are needed to ship a signed, notarized installer, and they are different types
# from the same account:
#
#   application   "Developer ID Application" — signs Snapper.app
#   installer     "Developer ID Installer"   — signs the .pkg
#
# Each needs its own key and its own signing request; a certificate issued for one cannot sign the
# other. KIND selects which one this run is dealing with.
KIND="application"
KEYFILE=""
CSRFILE=""

set_kind() {
  case "${1:-application}" in
    application|app)   KIND="application" ;;
    installer|pkg)     KIND="installer" ;;
    *) die "Unknown certificate kind '${1}' — expected 'application' or 'installer'." ;;
  esac
  KEYFILE="$SIGN_DIR/developer-id-$KIND.key"
  CSRFILE="$SIGN_DIR/developer-id-$KIND.certSigningRequest"
}
INTERMEDIATE_URL="https://www.apple.com/certificateauthority/DeveloperIDG2CA.cer"

# Scratch space for the PKCS#12 bundle, which contains the private key in cleartext. Declared at
# file scope, not inside a function: a trap registered against a `local` runs after that local has
# gone out of scope, so under `set -u` the cleanup aborts and the key material is left behind.
WORK=""
cleanup() { [ -n "$WORK" ] && [ -d "$WORK" ] && rm -rf "$WORK"; return 0; }
trap cleanup EXIT INT TERM

bold() { printf '\033[1m%s\033[0m\n' "$1"; }
die()  { printf '\033[31m%s\033[0m\n' "$1" >&2; exit 1; }

# Everything this script writes — keys, CSRs, the keychain password — is for this user's eyes only,
# from the moment it is created rather than after a chmod.
umask 077
mkdir -p "$SIGN_DIR"; chmod 700 "$SIGN_DIR"

# The keychain locks after an hour without use and whenever the Mac sleeps. `make` unlocks it right
# before each signing step, so builds never notice; a keychain that never locks leaves the Developer
# ID key usable by anything that asks for as long as the Mac is up.
LOCK_AFTER=3600

# The programs allowed to use the private keys without asking — rather than `-A`, which allows any
# program at all. The partition list set after import does the same job on current macOS; this is
# the access list the older code paths still consult.
SIGNING_TOOLS=(/usr/bin/codesign /usr/bin/productsign /usr/bin/productbuild /usr/bin/pkgbuild)

KCPASS=""

# Runs one `security` subcommand with its arguments read from stdin instead of its command line.
# Every command that carries the keychain password goes through here: an argument list is visible
# to every process on the machine through `ps`, stdin is not, and printf is a shell builtin, so the
# password never reaches an argument list on this side either. Interactive mode splits its input on
# whitespace, so no argument may contain any — true of the generated password and the keychain name.
security_with_secret() {
  local arg
  for arg in "$@"; do
    case "$arg" in
      *[[:space:]]*) die "Internal error: an argument to 'security $1' contains whitespace." ;;
    esac
  done
  printf '%s\n' "$*" | security -i
}

# The user keychain search list, one path per line, without the indentation and quotes `security`
# puts around each entry. Always read line by line and never word-split: a path may contain spaces.
search_list() {
  security list-keychains -d user | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//'
}

# Whether a search-list entry is this keychain, compared exactly. A substring match would also
# claim any other keychain whose name merely contains this one's.
is_this_keychain() {
  case "$1" in
    "$KEYCHAIN"|"${KEYCHAIN%-db}")
      return 0 ;;
  esac
  return 1
}

in_search_list() {
  local entry
  while IFS= read -r entry; do
    if is_this_keychain "$entry"; then return 0; fi
  done < <(search_list)
  return 1
}

# Takes this keychain out of the search list and puts every other entry back exactly as it was.
# (In the list at login it stops accepting its password; first in the list it also broke Messages
# sign-in, 2026-11-24.)
remove_from_search_list() {
  local entry
  local -a others=()
  while IFS= read -r entry; do
    [ -n "$entry" ] || continue
    if ! is_this_keychain "$entry"; then others+=("$entry"); fi
  done < <(search_list)
  # ${others[@]+...} because the bash macOS ships treats an empty array as unset under `set -u`.
  security list-keychains -d user -s ${others[@]+"${others[@]}"}
}

# The keychain file itself, whether or not it is in the search list. Current macOS adds `-db`.
keychain_file() {
  if [ -f "$KEYCHAIN" ]; then echo "$KEYCHAIN"; fi
}

# Overwrites a file before unlinking it. On APFS that does not promise the old blocks are gone, but
# it is the most a script can do — and the file no longer sitting at a known path is what matters.
shred_file() {
  local file="$1" size
  [ -f "$file" ] || return 0
  size="$(stat -f %z "$file")"
  if [ "$size" -gt 0 ]; then
    dd if=/dev/urandom of="$file" bs="$size" count=1 conv=notrunc 2>/dev/null || true
  fi
  rm -f "$file"
}

# ---------------------------------------------------------------- request

request() {
  if [ -f "$KEYFILE" ]; then
    bold "A key already exists at:"
    echo "  $KEYFILE"
    echo
    read -r -p "Replace it? Any certificate already issued for it becomes unusable. [y/N] " reply
    [[ "$reply" =~ ^[Yy]$ ]] || die "Left alone. Re-run with 'import' if you already have a .cer."
  fi

  # An email address and common name are required by the portal but are not what identifies the
  # certificate — the team the Apple ID belongs to is.
  local email name
  read -r -p "Apple ID email for your developer account: " email
  [ -n "$email" ] || die "An email address is required."
  read -r -p "Your name, as it should appear in the certificate: " name
  [ -n "$name" ] || die "A name is required."

  echo
  bold "==> generating a 2048-bit key and a certificate signing request"
  # Apple's portal rejects anything other than 2048-bit RSA. The key is written unencrypted, readable
  # only by you, and only until `import` has moved it into the keychain — which then deletes it.
  openssl req -new -newkey rsa:2048 -nodes -sha256 \
    -keyout "$KEYFILE" -out "$CSRFILE" \
    -subj "/emailAddress=$email/CN=$name/C=US" 2>/dev/null
  chmod 600 "$KEYFILE"

  local portal_choice download_name
  if [ "$KIND" = "installer" ]; then
    portal_choice='Software > "Developer ID Installer"'
    download_name="developerID_installer.cer"
  else
    portal_choice='Software > "Developer ID Application"'
    download_name="developerID_application.cer"
  fi

  cat <<INSTRUCTIONS

$(bold "Next, in a browser:")

  1. Open  https://developer.apple.com/account/resources/certificates/add
  2. Choose  $portal_choice
  3. Profile Type: "G2 Sub-CA (Xcode 11.4.1 or later)"
  4. Upload this file:

       $CSRFILE

     (revealed in Finder for you now)

  5. Download the certificate it produces — usually to ~/Downloads
  6. Come back and run:

       ./scripts/setup-developer-id.sh import ~/Downloads/$download_name

INSTRUCTIONS
  open -R "$CSRFILE" 2>/dev/null || true
}

# ---------------------------------------------------------------- import

import() {
  local cer="${1:-}"
  [ -n "$cer" ] || die "Usage: $0 import <path to the .cer Apple issued>"
  [ -f "$cer" ] || die "No such file: $cer"
  # The key is checked *after* the certificate's kind is read, further down: which key has to match
  # depends on which kind this is, and checking here would test whichever kind happened to be the
  # default.

  WORK="$(mktemp -d)"; chmod 700 "$WORK"

  bold "==> reading the certificate"
  # The portal hands back DER; openssl needs to be told, and this also validates the file.
  if ! openssl x509 -inform DER -in "$cer" -out "$WORK/cert.pem" 2>/dev/null; then
    openssl x509 -inform PEM -in "$cer" -out "$WORK/cert.pem" 2>/dev/null \
      || die "That does not look like a certificate."
  fi
  local subject; subject="$(openssl x509 -in "$WORK/cert.pem" -noout -subject 2>/dev/null || true)"
  echo "  $subject"
  # Infer the kind from the certificate itself rather than trusting the argument, so importing an
  # installer certificate cannot silently be matched against the application key.
  case "$subject" in
    *"Developer ID Application"*) set_kind application ;;
    *"Developer ID Installer"*)   set_kind installer ;;
    *) printf '  \033[33mwarning\033[0m: this is neither a "Developer ID Application" nor a "Developer ID Installer" certificate.\n'
       echo "  Those are the only two that matter for distributing outside the App Store."
       read -r -p "  Import it anyway? [y/N] " reply
       [[ "$reply" =~ ^[Yy]$ ]] || die "Stopped." ;;
  esac
  echo "  kind: Developer ID $KIND"
  if [ ! -f "$KEYFILE" ]; then
    # A successful import deletes the key file, so its absence may only mean this certificate is
    # already in the keychain. Matched by fingerprint, which is what find-identity prints.
    local sha1
    sha1="$(openssl x509 -in "$WORK/cert.pem" -noout -fingerprint -sha1 2>/dev/null | sed -e 's/.*=//' -e 's/://g')"
    if [ -n "$sha1" ] && security find-identity -p basic "$KEYCHAIN" 2>/dev/null | grep -i "$sha1" >/dev/null; then
      bold "This certificate is already imported into $KEYCHAIN — nothing to do."
      return 0
    fi
    die "No private key at $KEYFILE — run '$0 request $KIND' first."
  fi

  # Fail early rather than after importing: a key/certificate mismatch is the usual outcome of
  # re-running 'request' between downloading and importing.
  local keymod certmod
  keymod="$(openssl rsa -in "$KEYFILE" -noout -modulus 2>/dev/null)"
  certmod="$(openssl x509 -in "$WORK/cert.pem" -noout -modulus 2>/dev/null)"
  [ "$keymod" = "$certmod" ] \
    || die "This certificate was not issued for the key in $KEYFILE. Run '$0 request $KIND' and upload that CSR."

  bold "==> bundling key and certificate"
  # PBE-SHA1-3DES is pinned because Security.framework cannot read OpenSSL 3's AES-256-CBC/PBKDF2
  # default — `security import` rejects it with "Unknown format in import."
  openssl pkcs12 -export -out "$WORK/identity.p12" \
    -inkey "$KEYFILE" -in "$WORK/cert.pem" \
    -passout pass:transient -name "Snapper Developer ID $KIND" \
    -certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES -macalg sha1 2>/dev/null

  open_keychain

  bold "==> importing the identity"
  local tool
  local -a trusted=()
  for tool in "${SIGNING_TOOLS[@]}"; do
    if [ -x "$tool" ]; then trusted+=(-T "$tool"); fi
  done
  security import "$WORK/identity.p12" -k "$KEYCHAIN" -P transient ${trusted[@]+"${trusted[@]}"} >/dev/null
  # Authorises Apple's signing tools up front so no modal dialog interrupts a build.
  security_with_secret set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KCPASS" "$KEYCHAIN" >/dev/null 2>&1

  # The key is in the keychain now, encrypted and behind the access list above. The PEM copy on
  # disk is neither, and nothing needs it any more.
  shred_file "$KEYFILE"
  echo "  deleted $KEYFILE — the key now lives only in $KEYCHAIN"

  ensure_intermediate "$KCPASS"

  echo
  bold "==> identities now available"
  # An installer certificate is not a *code-signing* identity, so -p codesigning does not list it.
  # Querying both policies is the only way to show what was actually imported.
  security find-identity -v -p codesigning "$KEYCHAIN" 2>/dev/null | sed -n 's/^ *[0-9]) /  /p'
  security find-identity -v -p basic "$KEYCHAIN" 2>/dev/null \
    | { grep -i "Developer ID Installer" || true; } | sed -n 's/^ *[0-9]) /  /p'

  local team
  team="$(security find-identity -v -p codesigning "$KEYCHAIN" \
          | grep -o 'Developer ID Application: .*' | head -1 | sed -n 's/.*(\([A-Z0-9]*\))".*/\1/p')"
  echo
  if [ -n "$team" ]; then
    bold "Your Team ID is $team — you will need it in the next step."
  fi
  echo
  if xcrun notarytool history --keychain-profile "${SNAPPER_NOTARY_PROFILE:-snapper-notary}" >/dev/null 2>&1; then
    echo "Notarization credentials are already stored. Next:"
    echo "  make pkg          # build a signed installer"
    echo "  make release      # test, notarize, package, publish"
  else
    echo "Next:"
    echo "  make notary-setup # store the credentials notarytool needs"
    echo "  make release      # test, notarize, package, publish"
  fi
  echo
}

# Unlocks the distribution keychain into KCPASS, creating it only if there is no keychain at all. It
# may already hold the other Developer ID identity, so an existing keychain is never thrown away to
# make a new one without asking first.
#
# Whether it exists is read from the file rather than from `security show-keychain-info`, which
# raises a GUI password prompt when the keychain is locked or missing — and rather than from the
# search list, which other tools sometimes rewrite and which says nothing about the file.
open_keychain() {
  if [ -z "$(keychain_file)" ]; then
    create_keychain
    return
  fi

  if [ -f "$PWFILE" ]; then
    KCPASS="$(cat "$PWFILE")"
    security_with_secret unlock-keychain -p "$KCPASS" "$KEYCHAIN" \
      || die "Could not unlock $KEYCHAIN with the password saved in $PWFILE."
    # Applied again so a keychain made before it locked itself picks the setting up.
    security set-keychain-settings -l -u -t "$LOCK_AFTER" "$KEYCHAIN"
    if in_search_list; then
      echo "  $KEYCHAIN was in the keychain search list — taking it out"
      remove_from_search_list
    fi
    return
  fi

  printf '  \033[33mwarning\033[0m: %s exists, but its password file is missing:\n' "$KEYCHAIN"
  echo "    $PWFILE"
  echo "  Without it the keychain cannot be unlocked here. Replacing it deletes every identity"
  echo "  inside — including the other Developer ID certificate, if you have imported it."
  read -r -p "  Delete $KEYCHAIN and create an empty one? [y/N] " reply
  [[ "$reply" =~ ^[Yy]$ ]] \
    || die "Left alone. Restore $PWFILE, or remove the keychain yourself in Keychain Access."
  security delete-keychain "$KEYCHAIN"
  create_keychain
}

create_keychain() {
  bold "==> creating keychain $KEYCHAIN"
  KCPASS="$(openssl rand -base64 48 | LC_ALL=C tr -dc 'A-Za-z0-9' | cut -c1-32)"
  [ "${#KCPASS}" -eq 32 ] || die "Could not generate a keychain password."
  printf '%s' "$KCPASS" > "$PWFILE"; chmod 600 "$PWFILE"
  security_with_secret create-keychain -p "$KCPASS" "$KEYCHAIN"
  security set-keychain-settings -l -u -t "$LOCK_AFTER" "$KEYCHAIN"
  security_with_secret unlock-keychain -p "$KCPASS" "$KEYCHAIN"
}

# Without Apple's intermediate certificate, codesign cannot build a chain to a trusted root and
# fails with "unable to build chain". Xcode installs it; here it has to be fetched once.
ensure_intermediate() {
  local kcpass="$1"
  if security find-certificate -c "Developer ID Certification Authority" "$KEYCHAIN" >/dev/null 2>&1 \
     || security find-certificate -c "Developer ID Certification Authority" >/dev/null 2>&1; then
    echo "  Apple's Developer ID intermediate is already present."
    return
  fi

  echo
  bold "==> Apple's Developer ID intermediate certificate is missing"
  echo "  Without it, codesign cannot build a certificate chain and signing fails."
  echo "  It is a public certificate, downloaded from Apple:"
  echo "    $INTERMEDIATE_URL"
  read -r -p "  Download and add it to $KEYCHAIN? [Y/n] " reply
  if [[ "$reply" =~ ^[Nn]$ ]]; then
    echo "  Skipped. Add it by hand if signing fails with 'unable to build chain'."
    return
  fi

  local tmp; tmp="$(mktemp -d)"
  if curl -fsSL "$INTERMEDIATE_URL" -o "$tmp/DeveloperIDG2CA.cer"; then
    security import "$tmp/DeveloperIDG2CA.cer" -k "$KEYCHAIN" >/dev/null 2>&1 \
      && echo "  added." \
      || echo "  already present."
  else
    echo "  download failed — add it by hand from $INTERMEDIATE_URL if signing fails."
  fi
  rm -rf "$tmp"
  # Nothing secret here — a public CA certificate — but leaving temp dirs around is still untidy.
}

# ---------------------------------------------------------------- status

status() {
  bold "keychain"
  if [ -z "$(keychain_file)" ]; then
    echo "  $KEYCHAIN does not exist yet"
  elif in_search_list; then
    echo "  $KEYCHAIN is in the search list — it should not be ('$0 import' takes it out)"
  else
    echo "  $KEYCHAIN exists, outside the search list (as it should be)"
  fi
  bold "keys waiting for a certificate"
  # An imported key is deleted from disk and lives only in the keychain, so "none" here is the
  # normal state once both certificates are imported; the identities below say what is usable.
  for kind in application installer; do
    local f="$SIGN_DIR/developer-id-$kind.key"
    if [ -f "$f" ]; then
      echo "  $kind: $f"
    else
      echo "  $kind: none — run '$0 request $kind' if its identity is not listed below"
    fi
  done
  bold "identities that can sign code (the app)"
  security find-identity -v -p codesigning "$KEYCHAIN" 2>/dev/null | sed -n 's/^ *[0-9]) /  /p' \
    || echo "  none"
  bold "identities that can sign installers (the pkg)"
  security find-identity -v -p basic "$KEYCHAIN" 2>/dev/null | { grep -i "Developer ID Installer" || true; } | sed 's/^/  /' \
    || echo "  none — run '$0 request installer'"
}

case "${1:-}" in
  request) set_kind "${2:-application}"; request ;;
  import)  set_kind application; import "${2:-}" ;;
  status)  set_kind application; status ;;
  *) cat <<USAGE
Usage:
  $0 request [application|installer]   generate a key and a CSR to upload to Apple
  $0 import <file.cer>                 import the certificate Apple issued (kind is detected)
  $0 status                            show what is set up so far

"application" signs Snapper.app. "installer" signs the .pkg. Shipping a notarized
installer needs both; they are separate certificates from the same Apple account.
USAGE
     exit 1 ;;
esac
