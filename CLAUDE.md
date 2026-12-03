# Project rules

Standing rules for anyone (person or agent) changing this repo.

- **Nothing on ZFS changes.** No snapshots, datasets, pool commands, and no
  writes, chmod or chown under the ZFS-backed paths (the fileserver's
  bind-mounted shares /mnt/media, /mnt/other, /mnt/unsorted and their host
  folders). Guests live on the local drives (`local`, `local-lvm`).
  `scripts/check-guards.sh` enforces what it can in CI; see docs/SAFETY.md.
- **Changes go in through scripts and playbooks, idempotently.** No hand
  edits on the server or in `.env`; settings go through `setup-bitwarden.sh`
  / `env-set.sh` or repo files. Running anything twice changes nothing more.
- **Remove leftovers once verified.** When something is confirmed unused
  (a retired user, its password, an old folder), the repo removes it rather
  than keeping it around.
- **Leave hermesagent (CT 102) alone.** It isn't in the inventory.
- **Secrets stay in Bitwarden.** Never commit them, and never print them in
  logs or docs.
