#!/usr/bin/env bash
# Re-key one host's secrets file to a post-quantum age key (hybrid ML-KEM-768 + X25519).
# Run it ON that host (it needs the host's current age key to decrypt the file).
#
#   scripts/rekey-pq.sh [--check] [--yes] <hostname>   prepare: new key, .sops.yaml, re-wrap, rotate
#   scripts/rekey-pq.sh --finish <hostname>            after you verified: keep only the new key
#
#   --check   read-only: report whether the host is ready and what would happen
#   --yes     skip the "saved in 1Password?" confirmation
#
# Design: nothing is deleted. The old key stays in keys.txt (and in a dated backup) until --finish,
# and --finish only moves files aside. Every step is idempotent: fix a problem, run it again.
# Never pushes. Uses the sops and age from this repo's locked nixpkgs (nix shell --inputs-from).
# See docs/pq-rekey.md for the whole process, including rotating the secret values.
# Works with macOS system bash 3.2.
set -euo pipefail

CHECK_ONLY=0
ASSUME_YES=0
FINISH=0
HOST=""
for arg in "$@"; do
  case "$arg" in
    --check)   CHECK_ONLY=1 ;;
    --yes)     ASSUME_YES=1 ;;
    --finish)  FINISH=1 ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    -*)        echo "unknown option: $arg" >&2; exit 2 ;;
    *)         HOST="$arg" ;;
  esac
done
[ -n "$HOST" ] || { echo "usage: $0 [--check] [--yes] <hostname> | --finish <hostname>" >&2; exit 2; }

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AGE_DIR="${SOPS_AGE_DIR:-$HOME/.config/sops/age}"
AGE_KEY="$AGE_DIR/keys.txt"
NEW_KEY="$AGE_DIR/keys-pq.txt"
SECRETS="secrets/$HOST.yaml"
STAMP="$(date +%Y%m%d)"
BACKUP="$AGE_KEY.pre-pq-$STAMP"

say()  { printf '\n==> %s\n' "$*"; }
ok()   { printf '    ok: %s\n' "$*"; }
bad()  { printf '    PROBLEM: %s\n' "$*" >&2; FAILED=1; }
die()  { printf '    %s\n' "$*" >&2; exit 1; }
FAILED=0

# sops/age from the locked nixpkgs, so every Mac uses the same versions as the flake.
tool() { nix shell --inputs-from "$REPO" nixpkgs#sops nixpkgs#age -c "$@"; }
pubkey_of() { grep '^# public key:' "$1" | awk '{print $4}' | head -n 1; }
# Can KEYFILE decrypt the secrets file? (SOPS_AGE_KEY_FILE overrides the default key lookup.)
can_decrypt() { SOPS_AGE_KEY_FILE="$1" tool sops --decrypt "$SECRETS" >/dev/null 2>&1; }
current_anchor() { grep -E "&$HOST " "$REPO/.sops.yaml" | head -n 1 | awk '{print $3}'; }

cd "$REPO"
[ -f .sops.yaml ] || die "no .sops.yaml in $REPO"
[ -f "$SECRETS" ] || die "$SECRETS does not exist"
grep -qE "&$HOST " .sops.yaml || die ".sops.yaml has no '&$HOST' key anchor"

# ---------------------------------------------------------------------------------------------
if [ "$FINISH" = 1 ]; then
  say "Finish: keep only the post-quantum key for $HOST"
  [ -f "$NEW_KEY" ] || die "$NEW_KEY not found: run the prepare step first"
  can_decrypt "$NEW_KEY" || die "$SECRETS does not decrypt with the NEW key alone. Not touching keys.txt."
  ok "$SECRETS decrypts with the new key alone"
  if grep -q '^AGE-SECRET-KEY-1' "$AGE_KEY"; then
    retired="$AGE_KEY.x25519-retired-$STAMP"
    mv "$AGE_KEY" "$retired"
    cp "$NEW_KEY" "$AGE_KEY"
    chmod 600 "$AGE_KEY"
    ok "keys.txt now holds only the new key; the old one is in $retired"
  else
    ok "keys.txt has no classic key left; nothing to do"
  fi
  can_decrypt "$AGE_KEY" || die "decrypt with the new keys.txt failed; restore with: mv '$retired' '$AGE_KEY'"
  ok "decrypts with the new keys.txt"
  echo
  echo "    Remaining by hand (see docs/pq-rekey.md): revoke the OLD secret values, then delete"
  echo "    $AGE_KEY.pre-pq-* and $AGE_KEY.x25519-retired-* when you no longer need the old key."
  exit 0
fi

# ---------------------------------------------------------------------------------------------
say "Preflight for $HOST"
command -v nix >/dev/null || bad "nix is not installed"
[ -f "$AGE_KEY" ] || bad "$AGE_KEY not found (this must run on $HOST, which holds its key)"
git diff --quiet -- .sops.yaml "$SECRETS" && git diff --cached --quiet -- .sops.yaml "$SECRETS" \
  || bad ".sops.yaml or $SECRETS has uncommitted changes; commit or revert them first"
anchor="$(current_anchor)"
case "$anchor" in
  age1pq1*) ok ".sops.yaml already has a post-quantum key for $HOST; run with --finish when verified"
            exit "$FAILED" ;;
  age1*)    ok "current recipient is a classic X25519 key (${anchor:0:16}...)" ;;
  *)        bad "cannot read the current recipient for $HOST from .sops.yaml" ;;
esac
if [ -f "$AGE_KEY" ] && [ "$FAILED" = 0 ]; then
  can_decrypt "$AGE_KEY" && ok "$SECRETS decrypts with the current key" \
    || bad "$SECRETS does not decrypt with $AGE_KEY (wrong host, or the key is not the recipient)"
fi
[ "$FAILED" = 0 ] || die "Fix the problems above, then run again. Nothing was changed."

if [ "$CHECK_ONLY" = 1 ]; then
  say "Check only: would generate $NEW_KEY, replace the $HOST recipient, run sops updatekeys + rotate, commit locally."
  exit 0
fi

# ---------------------------------------------------------------------------------------------
say "1. New post-quantum key"
if [ -f "$NEW_KEY" ]; then
  ok "$NEW_KEY already exists, reusing it"
else
  tool age-keygen -pq -o "$NEW_KEY" 2>/dev/null
  chmod 600 "$NEW_KEY"
  ok "created $NEW_KEY"
fi
newpub="$(pubkey_of "$NEW_KEY")"
case "$newpub" in age1pq1*) ;; *) die "new key is not a post-quantum key (got '${newpub:0:12}'); is age too old?" ;; esac
ok "public key starts ${newpub:0:20}... (${#newpub} characters)"
echo
echo "    SAVE $NEW_KEY in 1Password NOW. If this key is lost, $SECRETS cannot be decrypted."
if [ "$ASSUME_YES" != 1 ]; then
  [ -t 0 ] || die "no terminal to confirm on; re-run interactively or pass --yes"
  read -r -p "    Saved in 1Password? [y/N] " a
  case "$a" in y|Y|yes) ;; *) die "Stopped. Re-run when it is saved. Nothing else was changed." ;; esac
fi

say "2. Add the new key to keys.txt (the old key stays until --finish)"
if [ ! -f "$BACKUP" ]; then cp -p "$AGE_KEY" "$BACKUP"; ok "backup: $BACKUP"; fi
if grep -qF "$newpub" "$AGE_KEY"; then
  ok "keys.txt already contains the new key"
else
  { echo; cat "$NEW_KEY"; } >> "$AGE_KEY"
  ok "appended the new key to $AGE_KEY"
fi

say "3. Point .sops.yaml at the new key"
tmp="$(mktemp)"
sed -E "s|(&$HOST )age1[a-z0-9]+|\\1$newpub|" .sops.yaml > "$tmp"
grep -qF "&$HOST $newpub" "$tmp" || { rm -f "$tmp"; die "could not update .sops.yaml"; }
cat "$tmp" > .sops.yaml; rm -f "$tmp"
ok ".sops.yaml updated for $HOST"

say "4. Re-wrap and rotate $SECRETS"
SOPS_AGE_KEY_FILE="$AGE_KEY" tool sops updatekeys -y "$SECRETS"
SOPS_AGE_KEY_FILE="$AGE_KEY" tool sops rotate -i "$SECRETS"
ok "recipient replaced and data key rotated"

say "5. Verify"
can_decrypt "$NEW_KEY" || die "does NOT decrypt with the new key alone. Restore: git checkout .sops.yaml $SECRETS (the old key is still in keys.txt)"
ok "decrypts with the new key alone"
if can_decrypt "$BACKUP"; then
  bad "the OLD key can still decrypt $SECRETS; the old recipient was not removed. Investigate before pushing."
else
  ok "the old key can no longer decrypt it (expected)"
fi

git add .sops.yaml "$SECRETS"
git commit -q -m "$HOST: re-key secrets to a post-quantum age key"
ok "committed locally (not pushed)"

cat <<MSG

Next, by hand (full detail in docs/pq-rekey.md):
  1. Rotate the secret VALUES in $SECRETS (sops $SECRETS): at least pve_token. Make the new
     value first, store it, then revoke the old one. Old values are still in public git history.
  2. Run nixup (or darwin-rebuild switch) and confirm the secrets are still decrypted at activation.
  3. Push the commit, then run: scripts/rekey-pq.sh --finish $HOST
MSG
