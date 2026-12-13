#!/usr/bin/env bash
# Update flake inputs and rebuild the current machine's configuration.
# The nixup zsh alias calls this (after brewup). On success, commits and
# pushes flake.lock to main so the other Mac picks it up with a plain pull.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOSTNAME="$(hostname -s)"

cd "${REPO_DIR}"

# Don't replace Brave while it runs (resets its Local Network permission).
"${REPO_DIR}/scripts/guard-brave.sh"
# Watch both Brave flavours (Browser = old, Origin = new) for a replaced app bundle.
brave_stamp() {
  /usr/bin/stat -f %m "/Applications/Brave Browser.app" 2>/dev/null || echo none
  /usr/bin/stat -f %m "/Applications/Brave Origin.app" 2>/dev/null || echo none
}
BRAVE_BEFORE="$(brave_stamp)"

echo "==> Syncing repo..."
git pull --rebase --autostash

echo "==> Updating flake inputs..."
nix flake update

echo "==> Rebuilding ${HOSTNAME}..."
if ! sudo darwin-rebuild switch --flake "${REPO_DIR}#${HOSTNAME}"; then
  echo "==> Rebuild failed; clearing Nix fetch caches and retrying once..."
  rm -rf ~/.cache/nix/tarball-cache
  rm -f ~/.cache/nix/fetcher-cache-v4.sqlite*
  sudo darwin-rebuild switch --flake "${REPO_DIR}#${HOSTNAME}"
fi

# brew upgrade / darwin-rebuild can quit 1Password, which closes the SSH agent
# socket. Commit signing (op-ssh-sign) and git push both need it, so relaunch it
# and wait for the agent before touching git. ssh-add -l exits 2 when it can't
# reach the agent (0/1 mean the agent answered).
ensure_1password() {
  ssh-add -l >/dev/null 2>&1 && return 0
  [ $? -ne 2 ] && return 0
  echo "==> 1Password agent not reachable; launching 1Password..."
  /usr/bin/open -a 1Password
  for _ in $(seq 1 60); do
    sleep 1
    ssh-add -l >/dev/null 2>&1
    [ $? -ne 2 ] && { echo "==> 1Password agent is up (unlock it if prompted)."; return 0; }
  done
  return 1
}

# Only reached if the rebuild succeeded, so a broken lock is never pushed.
if git diff --quiet -- flake.lock; then
  echo "==> flake.lock unchanged; nothing to push."
else
  ensure_1password || echo "==> WARNING: 1Password agent still unreachable; commit/push may fail." >&2
  echo "==> Committing flake.lock..."
  git add flake.lock
  # Don't let a signing failure abort the script silently; say what to run.
  if git commit -m "flake.lock: update $(date +%F) (${HOSTNAME})" -- flake.lock; then
    ensure_1password || true
    git push || echo "==> WARNING: push failed; flake.lock is committed locally. Run 'git -C ${REPO_DIR} push' once 1Password is unlocked." >&2
  else
    echo "==> WARNING: commit failed (signing?); flake.lock is updated but uncommitted. Open/unlock 1Password, then run: git -C ${REPO_DIR} commit -am 'flake.lock update' && git push" >&2
  fi
fi

if [ "$(brave_stamp)" != "${BRAVE_BEFORE}" ]; then
  echo "==> Brave was replaced during this run: open it and allow the Local Network prompt if it appears."
fi
