# Coaching memory to import (git-ignored)

Put `coaching-import.json` here and run `playbooks/workout.yml` (or
`scripts/workout-setup.sh`): it imports the facts, ★/⊘ marks and
preferences into speediance-mcp on the workout container. Facts already
there are skipped, so running it again adds nothing. The file is personal,
so `*.json` here is git-ignored. Format: `ansible/playbooks/files/speediance-import.py`.
