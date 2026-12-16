# Workout coach: Speediance MCP + Claude Code (CT 103)

A self-hosted replacement for the GM Manager connector, with nothing on the
internet. One container runs both:

- **[speediance-mcp](https://github.com/labatt/speediance-mcp)** (MIT,
  unofficial: it uses the private API behind the Speediance app, so it can
  break when Speediance changes something). Session history and per-set
  logs, exercise trends, estimated 1RM and `suggest_load`, creating, editing
  and scheduling workouts, ★/⊘ exercise marks and a coaching memory.
- **Claude Code**, which starts speediance-mcp itself as a local (stdio) MCP
  server. The MCP server never listens on a port.

You reach it from claude.ai and the Claude app through **Remote Control**:
Claude Code connects *out* to Anthropic, so there's no public URL, no
Tailscale Funnel and no port forward. Inbound, the container only takes SSH
from your home LAN (`group_vars/all/firewall.yml`).

| | |
|---|---|
| Container | CT 103 `workout`, `tofu/workout.tf`: 2 cores, 4 GB RAM (Claude Code asks for 4), 16 GB on `local-lvm`, VLAN 50. Nothing on ZFS |
| Set up by | `ansible/playbooks/workout.yml`, settings in `ansible/inventory/host_vars/workout/workout.yml` |
| Runs as | `coach` (no sudo), working folder `/home/coach/workout` |
| Speediance sign-in | `speediance/email`, `speediance/password` in Bitwarden; client type `nano` (`speediance_client_type`), unit `lb` (`speediance_unit`) |
| Remote Control | systemd service `claude-remote-control`, listed as "Workout coach" |
| Backups | coaching memory nightly to `/var/backups/workout` (30 days), weekly to Google Drive `Backups/workout` (120 days) |

## Setting it up

One command, from the repo on your computer. It's safe to re-run: every
step checks first and skips what's done, and it previews each playbook
(`--check --diff`) and asks before applying it.

```sh
scripts/workout-setup.sh
```

1. **Speediance sign-in and coaching memory into Bitwarden.** If
   `speediance/email` or `speediance/password` is missing, it runs
   `scripts/setup-bitwarden.sh`, which asks only for what's missing. If
   `speediance/coaching-import` is missing, it finds `coaching-import.json`
   on its own (`--import FILE`, else `ansible/files/apps/workout/`, else the
   newest one in `~/Downloads`), checks it and stores it there.
2. **The container.** `scripts/apply.sh` (the checked plan, then asks).
   This also refreshes the Bitwarden IDs Ansible reads.
3. **Inside the container.** `lxc-guests`, `users`, `tailscale` (limited to
   `workout`), `firewall`, then `workout.yml`. That last one installs
   speediance-mcp and Claude Code, signs speediance-mcp in from Bitwarden,
   imports your coaching memory (below), adds speediance-mcp to Claude Code,
   and sets up the backups and the Remote Control service.
4. **Claude Code sign-in (needs you).** It runs `claude auth login` in your
   terminal. Open the link on any device, sign in with your Claude account,
   and paste the code back.
5. **Remote Control.** It starts the service. The very first time, Claude
   Code asks two questions a script can't answer for you: whether to trust
   the folder, and whether to turn Remote Control on. If the service doesn't
   stay up, the script runs it in your terminal once. Answer `y` to both,
   wait for the session URL, then press Ctrl+C. After that it runs on its own
   and comes back after reboots.

Then open claude.ai/code or the Claude app: "Workout coach" is in the
session list. Ask it something like *"How did last week go?"*.

To change only the container's setup later (a new speediance-mcp commit,
other allowed tools), run the playbook:

```sh
source scripts/load-secrets.sh && cd ansible
VIA_LAN=1 ansible-playbook playbooks/workout.yml --check --diff
VIA_LAN=1 ansible-playbook playbooks/workout.yml --diff
```

## Moving over from GM Manager

### Coaching memory

GM Manager's coaching notes and exercise notes were exported on
2026-12-16 into `coaching-import.json` (in the project's files, not in
git). Download it; `scripts/workout-setup.sh` picks it up from `~/Downloads`
and stores it in Bitwarden as `speediance/coaching-import`, and from then on
`workout.yml` imports it from there on every run, rebuilds included, so the
file can go. Facts that are already there come back as duplicates and aren't
saved again, so re-running adds nothing. (Without Bitwarden, the playbook
also reads the git-ignored `ansible/files/apps/workout/coaching-import.json`.)

What's in it, and how it maps:

| GM Manager | speediance-mcp |
|---|---|
| Coaching memory (5 facts) | Facts: the climbing goal, equipment (bench, dumbbells), the no-supersets and seated-pulldown preferences, and the bench-press note as an observation that expires on the same day as before (2027-01-16) |
| Exercise notes (24) | One preference fact each, scoped `exercise:<groupId>`, starting "Exercise note for …". speediance-mcp has no per-exercise notes, so they ride along in `get_preferences` |
| ★/⊘ marks | None were set |
| Structured preferences | Only a detected age band, which speediance-mcp doesn't use |

The format (facts, marks, preferences) is in
`ansible/playbooks/files/speediance-import.py`. New coaching facts normally
come from talking to the coach; the import is for moving over.

### One login per client type

Speediance allows one signed-in session per client type, and a new sign-in
signs out whatever used that type. The phone app is `phone`, the Gym Monster
`gym-monster`, and `bike` is speediance-mcp's default, which other tools may
copy. This setup uses `nano`, which is free unless you own a Gym Nano. If
GM Manager or your phone starts getting signed out, change
`speediance_client_type` and re-run the playbook: it signs in again with the
new type.

### Turning GM Manager off

Once the import looks right (ask the coach to *"list my facts"*), and you've
used it for a session or two:

1. Disconnect the GM Manager connector in claude.ai (Settings → Connectors).
2. If you no longer want the GM Manager account, delete it at
   manager.gmvoice.tech.

What you lose compared with GM Manager: nutrition, sending workouts to
Garmin, weekly reports, copying days from official programs, Dynamic Weight
modes, and automatic import of off-machine activity. Off-machine workouts can
still be logged by hand (`log_off_machine_workout`), and Strava can fill some
of the gap (below).

## Strava and Google Calendar

Claude Code signed in with your claude.ai account also gets the connectors
you've added in claude.ai, so Strava and Google Calendar work in the coach
sessions without any setup here. Check with `/mcp` in a session. Nothing
about them is stored in the container.

## Using it from your Workout project

The Remote Control server is also what lets a Claude project use this
machine. In the Workout project, add it as a device (the project's settings
offer the Remote Control machines signed in to your account) and choose
`/home/coach/workout` as the folder. Workout threads then run here, with
speediance-mcp. This is done in the Claude app; there's no API for it.

## Permissions

`/etc/claude-code/managed-settings.json` (from `workout_mcp_allowed_tools`)
lets Claude read your training and create, edit and schedule workouts
without asking. Deleting a workout or an off-machine day, and unscheduling,
ask first, as does anything outside speediance-mcp. Remote Control sessions
start in the `default` permission mode (`workout_rc_permission_mode`), so a
prompt shows on your phone when something needs a yes.

## Backups and restoring

`workout-backup.timer` copies speediance-mcp's database (facts, marks,
preferences, the off-machine log) every night with `sqlite3 .backup`, and
`workout-drive-copy.timer` sends the newest copy to Google Drive on Sundays,
encrypted with drive-backup ([BACKUPS.md](BACKUPS.md)). Everything else
(the Speediance sign-in, Claude Code, the settings) comes back from the repo
and Bitwarden.

To restore, inside the container (`pct enter 103`):

```sh
systemctl stop claude-remote-control
export BWS_KIT_SERVICE=drive-backup DRIVE_BACKUP_FOLDER=Backups/workout PATH="/root/.local/bin:$PATH"
drive-backup get workout-memory-<date>.db /var/backups/workout/workout-memory-<date>.db   # or use a local one
install -o coach -g coach -m 600 /var/backups/workout/workout-memory-<date>.db \
  /home/coach/.config/speediance-mcp/speediance-mcp.db
systemctl start claude-remote-control
```

## Updating

- **Claude Code** comes from Anthropic's signed apt repository (stable
  channel), so it updates with everything else in `playbooks/updates.yml`.
  The playbook refuses a signing key whose fingerprint isn't Anthropic's.
- **speediance-mcp** is pinned to a commit (`speediance_mcp_version`). It's a
  young project, so read its commits, then bump the commit and run
  `playbooks/workout.yml`. Remote Control restarts to pick it up.

## Manual steps (can't be scripted)

1. Signing Claude Code in (`claude auth login`): a browser sign-in.
   `workout-setup.sh` runs it for you.
2. The first Remote Control run's two questions (trust the folder, turn
   Remote Control on). `workout-setup.sh` runs it for you.
3. Downloading `coaching-import.json` once (the setup script takes it from
   there into Bitwarden).
4. Adding the machine to the Workout project, in the Claude app.
5. Disconnecting GM Manager in claude.ai, once you're happy.

## Troubleshooting

| Symptom | Fix |
|---|---|
| The coach says Speediance isn't signed in | Re-run `scripts/workout-setup.sh` (signs in again from Bitwarden). If you changed your Speediance password, update `speediance/password` in Bitwarden first |
| Your phone app or the machine keeps getting signed out | Another device uses `speediance_client_type`; pick a free one (above) |
| "Workout coach" isn't in the session list | `pct exec 103 -- journalctl -u claude-remote-control -n 30`. "Workspace not trusted" or a Remote Control question: run `scripts/workout-setup.sh` again. Signed out: same |
| Remote Control dropped after a long outage | It restarts on its own after 30 seconds (`Restart=always`) |
