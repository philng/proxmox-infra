# Testing a change before it touches the node

Every change goes through three gates, in this order. A change only moves
to the next gate once the one before it passes.

| Gate | What runs | Touches the node? | Who may start it |
|------|-----------|-------------------|------------------|
| 1. CI | static checks on every PR | no | automatic |
| 2. Dry run | `scripts/dry-run.sh` against the live node | reads only | anyone, unattended |
| 3. Apply | `scripts/apply.sh`, playbooks without `--check` | **yes** | only after Philip says yes |

## 1. CI (and pre-commit)

`.github/workflows/checks.yml` has no credentials and never plans or
applies. It installs the toolchain with the same `scripts/bootstrap.sh` your
Mac uses, then:

- `scripts/doctor.sh --tools`: every tool the scripts call (tofu, jq, bws,
  bw, ansible-playbook, pre-commit, the Ansible collections) is installed.
- `pre-commit run --all-files`: shellcheck, gitleaks, ansible-lint,
  `tofu fmt` and `tofu validate`, the ZFS/storage guards
  (`scripts/check-guards.sh`), `scripts/check-ansible.sh`, and
  `scripts/check-prompts.sh` (no script waits for a terminal that isn't
  there; see below).

`scripts/check-ansible.sh` works offline from a copy of
`inventory/hosts.yml.example` with the optional VMs turned on. For every
playbook it checks the syntax, that each play matches at least one host, and
that the task list loads. It renders how Ansible reaches each host (with
`VIA_LAN=1` and `VIA_LAN=0`), then runs the tests in `ansible/tests/`.

`.github/workflows/bootstrap-macos.yml` runs the same bootstrap on macOS
when the toolchain changes (`mise.toml`, `bootstrap.sh`, requirements).

Run it all locally before pushing (pre-commit also runs on `git commit`):

```bash
pre-commit run --all-files
```

### Adding a regression test

When a template or filter breaks on real data, add a small playbook to
`ansible/tests/` that runs on localhost and asserts the right answer for the
input that broke (see `ansible/tests/filters.yml`). It must not connect to
anything or read Bitwarden. `scripts/check-ansible.sh` runs every file
there.

### Scripts without a terminal

A Claude session over Remote Control has no terminal, so a script that asks
something there used to wait forever. Every prompt now goes through
`scripts/lib/ask.sh`, which asks only when a person can answer (a terminal,
and not inside Claude Code). Otherwise it answers or stops at once, exit 3,
with a line starting `NEEDS YOU:` that says what it wanted:

- **Yes/no** (apply this plan?): `ASK_YES=1` answers yes. Claude sets it
  only after you said yes to that change.
- **Plain values** (the node's address): a flag or `.env`, as the message says.
- **Secrets** are never passed through Claude: the script skips them and
  names the Bitwarden key to add in the Bitwarden app instead.
- **Steps only a person can do** (a password, a sign-in code): run the script
  with `scripts/needs-you.sh <script>`, which starts it in a tmux session,
  then `tmux attach -t needs-you` (or over SSH) to answer. What you type
  isn't echoed, so Claude never sees it; `scripts/needs-you.sh --status`
  shows how it ended.

`ASK_INTERACTIVE=1` forces asking, for a person at a terminal inside Claude
Code.

## 2. Dry run against the node

```bash
scripts/dry-run.sh                      # tofu plan + every previewable playbook
scripts/dry-run.sh users tailscale      # only these playbooks (and tofu)
scripts/dry-run.sh --no-tofu app-config # playbooks only
scripts/dry-run.sh --limit adguard      # one host
```

It loads `.env` and the Bitwarden secrets like `scripts/apply.sh` does, then:

1. Runs `scripts/check-plan.sh` (a `tofu plan` that is refused if it would
   delete, replace or touch storage), prints what would change and deletes
   the plan file, so nothing is left to apply by accident.
2. Runs each playbook with `--check --diff`, logging to
   `.dry-run/<time>/<playbook>.log` (git-ignored). One failure doesn't stop
   the rest.
3. Prints a summary, and lists any repo file the preview changed.

Nothing is applied, so a dry run may run unattended, including by Claude
working on your Mac over Remote Control.

What `--check` can't show:

- `raw`, `command` and `shell` tasks are skipped unless they're marked
  `check_mode: false`. In this repo those are read-only lookups (GitHub
  keys, `ip -6 route`), the HAOS script's own dry run, and edits to the
  **repo's** copy of a config (`smb-normalize.yml`). The summary lists the repo files that changed; review them
  with `git diff`.
- A task that depends on an earlier task's real result (a download, a
  reboot) may fail or report differently in check mode.
- `fedora.yml` starts with `raw` commands (stock CoreOS has no Python), so
  it can't be previewed at all and isn't in the default list. New VMs and
  first-run steps like that are tested on a throwaway guest (below).
- `rotate-credentials.yml`, `app-config-pull.yml` and `ssh-keys.yml` aren't
  part of a dry run: they're on-demand or write to your computer.

## 3. Applying

Only after a clean dry run, and only with Philip's explicit yes for that
change: `scripts/apply.sh` (it shows the plan and asks again), then the
playbooks without `--check`. When Claude prepares a change, it stops after
the dry run, shows the result and waits.

## Throwaway test guests

Something a dry run can't cover (a new VM, a playbook's first run) is tried
on a **new** guest made for the test, then removed:

- Only with Philip's yes, given for that test.
- Disks on the local drives only (`local-lvm`), never on ZFS. The guards
  refuse anything else.
- A new, unused VMID. Never the existing guests: fileserver (100),
  adguard (101), Home Assistant (110) or Fedora CoreOS (111).
- Removed again once the test is done (also with a yes), together with
  anything made only for it.

## Rules that always hold

- Nothing on ZFS changes, in any gate (docs/SAFETY.md).
- Every change goes in through the repo's scripts and playbooks, and running
  anything twice changes nothing more.
- Secrets stay in Bitwarden and out of logs. The dry-run logs are
  git-ignored, and tasks that handle secrets use `no_log`.
