# Coaching memory to import (git-ignored)

Normally not needed: `scripts/workout-setup.sh` stores the coaching memory
(the GM Manager export) in Bitwarden as `speediance/coaching-import`, and
`playbooks/workout.yml` imports it from there. Only when Bitwarden has none
does the playbook read `coaching-import.json` from this folder. The file is
personal, so `*.json` here is git-ignored. Format:
`ansible/playbooks/files/speediance-import.py`.
