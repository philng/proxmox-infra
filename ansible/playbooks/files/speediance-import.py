"""Import coaching memory into speediance-mcp (playbooks/workout.yml, docs/WORKOUT.md).

Run with speediance-mcp's own Python, as the user it runs as:
    python3 -I speediance-import.py IMPORT.json [--dry-run]

IMPORT.json holds any of:
    facts:        [{text, kind, category, severity?, scope?, expires_days?, source?}, ...]
                  the same fields as speediance-mcp's import_facts tool
    marks:        [{groupId, mark: preferred|avoided, name?, reason?}, ...]
    preferences:  {goal?, training_days?, session_minutes?, load_anchors?,
                   owned_equipment?, unusable_equipment?}

Safe to re-run: facts already saved come back as duplicates and aren't saved
again, and marks and preferences are set to the same values. Prints one JSON
line: {"changed": bool, "accepted": n, "deduped": n, "rejected": [...], ...}.
"""

import json
import sys

from speediance_mcp.memory import Memory
from speediance_mcp.paths import data_dir


def main() -> int:
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    dry_run = "--dry-run" in sys.argv[1:]
    if len(args) != 1:
        print(__doc__, file=sys.stderr)
        return 2
    with open(args[0], encoding="utf-8") as handle:
        data = json.load(handle)

    memory = Memory(data_dir() / "speediance-mcp.db")
    try:
        facts = data.get("facts") or []
        report = memory.import_facts(facts, dry_run=dry_run) if facts else {
            "accepted": [], "deduped": [], "rejected": []}

        marks_changed = 0
        current = memory.marks()
        for mark in data.get("marks") or []:
            group_id = int(mark["groupId"])
            want = str(mark["mark"]).strip().lower()
            have = current.get(group_id)
            if have and have.get("mark") == want and (have.get("reason") or "") == (mark.get("reason") or ""):
                continue
            marks_changed += 1
            if not dry_run:
                memory.mark_exercise(group_id, want, mark.get("name", ""), mark.get("reason", ""))

        prefs = {k: v for k, v in (data.get("preferences") or {}).items() if v is not None}
        before = memory.preferences()
        prefs_changed = any(before.get(k) != v for k, v in prefs.items())
        if prefs_changed and not dry_run:
            memory.set_preferences(**prefs)
    finally:
        memory.close()

    result = {
        "changed": bool(report["accepted"] or marks_changed or prefs_changed),
        "dryRun": dry_run,
        "accepted": len(report["accepted"]),
        "deduped": len(report["deduped"]),
        "rejected": [{"text": r["input"].get("text", "")[:80], "reason": r["reason"]} for r in report["rejected"]],
        "marks": marks_changed,
        "preferences": prefs_changed,
    }
    print(json.dumps(result))
    return 1 if report["rejected"] else 0


if __name__ == "__main__":
    sys.exit(main())
