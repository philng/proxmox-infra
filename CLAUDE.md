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
- **Dry run first; apply only with a yes.** CI's static checks, then
  `scripts/dry-run.sh` (read-only, fine unattended), then `scripts/apply.sh`
  or a real playbook run only after Philip says yes to that change. New
  things are tried on a throwaway guest on `local-lvm`, never on 100, 101,
  110 or 111. See docs/TESTING.md.
- **Test on a fresh system before handing over a run.** A playbook for a
  new guest runs first against a fresh container of the same OS in CI
  (like `scripts/test-claude-admin-vm.sh`): preview, real run, and a re-run
  that changes nothing. Fix everything it finds in one go, then ask Philip
  to run it once.
- **Secrets stay in Bitwarden.** Never commit them, and never print them in
  logs or docs.
- **Write as if the repo were public.** Home-specific details (tailnet name,
  device MACs and the like) go in `.env` or git-ignored files, not git.
- **UniFi is shared with the unifi-infra repo.** Who owns what is in
  docs/NETWORK.md, *Shared with unifi-infra*; keep it in step with
  unifi-infra's README and CLAUDE.md. In short: unifi-infra owns networks,
  VLAN IDs, DHCP reservations and the zone firewall; never change those from
  here, and use DHCP in guests, not static IPs. This repo owns guests, the
  node, `vmbr0` and each of its guests' VLAN tag, set only through
  `guest_vlans` in `lan.yml`. Every guest carries the Proxmox tag `tofu`, so
  unifi-infra's `proxmox:tags` leaves it alone (`check-guards.sh` enforces
  both).
