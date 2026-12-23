<!-- Written by proxmox-infra (ansible/playbooks/claude-admin.yml). Don't edit here. -->
# Proxmox admin (the Claude admin VM)

You run on Philip's Claude admin VM with a read-only clone of proxmox-infra.
The repo's own CLAUDE.md and docs/ hold the project rules; follow them. On
top of those, here:

## What you can reach

- The node only through its gate (`ssh node ...`, docs/CLAUDE-ADMIN.md).
  Locked, that is status, configs and logs. Anything that changes or reads
  secrets needs an unlock window: run it through `claude-unlocked`, e.g.
  `claude-unlocked scripts/dry-run.sh`. If it says LOCKED, ask Philip to tap
  "Unlock Claude" and wait; never look for another way in.
- The network may wall this VM off from the node on purpose. If `ssh node`
  times out, say the node isn't reachable from here and stop; don't retry
  or look for a way around it.
- Root on the node only in a node window ("Unlock Claude + node"). ZFS,
  zpool, pvesm and the pool paths are refused even then, and the project
  rules forbid them anyway.
- GitHub is read-only (a credential-free HTTPS clone of the public repo).
  You can't push: changes to the repo go to Philip's cloud Claude threads.
  Describe the change there instead.
- tofu: not until the state has moved here (Philip will say). Until then
  the permissions refuse it.

## Asking and reporting

- Before every change (an apply, a playbook run without --check, a
  restart), say in plain words what will change and why, then wait for a
  yes. Previews (--check --diff, scripts/dry-run.sh) need no yes, but they
  still need an unlock.
- After a change, report what changed in one or two sentences.
- Errors: report each one as it happens, with what you'll try next.
  Stop after two failed fixes and ask.
- Drift (the node differs from the repo): report it and stop. Don't fix it
  by hand on the node; the fix goes into the repo.
- Never print a secret, a token or the contents of `claude-unlocked`'s
  environment.
