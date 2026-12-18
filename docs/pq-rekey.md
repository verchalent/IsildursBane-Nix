# Re-keying secrets to post-quantum age keys

Each host's `secrets/<host>.yaml` is encrypted to that host's age key. Classic age keys (X25519) can
be broken by a future quantum computer. Since 2025 age has post-quantum keys (hybrid ML-KEM-768 +
X25519, public keys start `age1pq1`), and `age-keygen` makes them by default from age 1.4.0.
This repo is public, so the encrypted files in its history can be copied today and opened later.

Background and the research behind this: the vault note `Personal/Projects/Nix/Post-Quantum sops-age Evaluation.md` (OPS-187).

## What is already supported

- sops 3.13.3 and age 1.4.0 are in the locked nixpkgs. sops-nix is pinned to sops 3.13.3, which reads
  `age1pq1` recipients and `AGE-SECRET-KEY-PQ-1` identities, so activation can decrypt with a PQ key.
- Every Mac holds a native age key in `~/.config/sops/age/keys.txt` (not SSH-to-age), one recipient
  per secrets file, so nothing blocks the change.
- Not yet proven here: a live decrypt on a Mac. The script checks this itself (step 5) and
  stops if it fails.

## Why not just add a recipient

`sops updatekeys` wraps the same data key to the new recipient. Anyone with an old copy of the file
can still open that data key through the old X25519 recipient. A real fix is: new recipient, remove the
old one, **rotate the data key** (`sops rotate`), and **change the secret values**, because old commits
still hold the old values.

## What needs rotating

| Secret | Is it sensitive? | Action |
|---|---|---|
| `pve_token` | Yes (Proxmox API token) | Create a new token in Proxmox, store it, delete the old one |
| `pve_ssh_target` | Low (a `user@host`) | Nothing needed |
| `git_signing_key` | No: it is the SSH signing **public** key | Nothing needed; it was never secret |

## Process (per host: `toyotama`, `ungyo`)

Run on the host itself, in this repo, on the branch that has `scripts/rekey-pq.sh`.

1. **Check first (changes nothing):**
   ```bash
   scripts/rekey-pq.sh --check <host>
   ```
2. **Prepare:**
   ```bash
   scripts/rekey-pq.sh <host>
   ```
   It generates a PQ key in `~/.config/sops/age/keys-pq.txt`, asks you to **save it in 1Password**,
   appends it to `keys.txt` (old key kept, plus a dated backup), replaces the host's recipient in
   `.sops.yaml`, runs `sops updatekeys` and `sops rotate`, proves the file opens with the new key
   alone and no longer with the old one, then commits locally. It never pushes.
3. **Rotate the values:** `sops secrets/<host>.yaml`, put in the new `pve_token`, save.
   Then revoke the old token in Proxmox. Do not skip this: the old value is still in git history.
4. **Check activation:** run `nixup` (or `darwin-rebuild switch --flake .#<host>`) and confirm it
   switches without a sops error.
5. **Push** the commit (Justin approves).
6. **Finish:**
   ```bash
   scripts/rekey-pq.sh --finish <host>
   ```
   Keeps only the new key in `keys.txt`; the old one moves to `keys.txt.x25519-retired-<date>`.
   Delete that and the `.pre-pq-<date>` backup once you are happy.

## Order and safety

- Steps 1 to 4 are reversible while the old key is still in `keys.txt`. If step 2 fails after changing
  files: `git checkout .sops.yaml secrets/<host>.yaml`, then run again.
- If the new key is lost, the file is lost. The 1Password copy in step 2 is the only backup.
- Do the hosts one at a time. `toyotama` and `ungyo` have separate files and keys; they do not depend on each other.
- Plain `age` refuses to mix classic and PQ recipients in one file. sops does not mind. This repo uses
  one recipient per file, so it does not matter here.

## New hosts

`scripts/bootstrap-darwin.sh` uses `nix shell nixpkgs#age -c age-keygen`, which is PQ by default now,
so a newly bootstrapped host (`okuninushi`) gets a PQ key and needs no re-key. The public key is about
2000 characters long, so the `.sops.yaml` entry will look long; that is normal.

## Not done

- Hardware-token keys (`age1tagpq1...`) are out of scope.
- A backup recipient (a second PQ key held offline) is not set up. Decide separately.
