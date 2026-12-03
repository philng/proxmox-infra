#!/usr/bin/env python3
"""Make every share in an smb.conf read and write files as one Linux account.

  smb-share-owner.py <smb.conf> <user> <group> [share-to-skip ...]

Adds or corrects `force user` and `force group` in each share section
([global] and any share named on the command line are left alone). Whoever logs
in to Samba, files are then read and written as that account, so the files
on disk keep their owner and nothing is re-owned. Prints "changed" when it
rewrote the file. Safe to re-run: a file that is already right is untouched.
Used by ansible/tasks/smb-normalize.yml on the repo copy of smb.conf.
"""
import re
import sys

HEADER = re.compile(r"^\s*\[([^\]]+)\]")
OPTION = re.compile(r"^(\s*)(force user|force group)\s*=", re.IGNORECASE)
ANY_OPTION = re.compile(r"^(\s*)[A-Za-z][A-Za-z0-9 :_-]*=")


def fix_section(lines, wanted):
    """lines: the section's body lines. Returns the fixed body."""
    indent = "\t"
    for line in lines:
        m = ANY_OPTION.match(line)
        if m:
            indent = m.group(1) or "\t"
            break
    out, seen = [], set()
    for line in lines:
        m = OPTION.match(line)
        if m:
            key = m.group(2).lower()
            if key in seen:
                continue  # drop a repeated line: Samba uses the last one
            seen.add(key)
            line = f"{m.group(1) or indent}{key} = {wanted[key]}\n"
        out.append(line)
    missing = [k for k in wanted if k not in seen]
    if missing:
        # After the last option, before any trailing blank or comment lines.
        at = len(out)
        while at > 0 and (not out[at - 1].strip() or out[at - 1].lstrip().startswith(("#", ";"))):
            at -= 1
        out[at:at] = [f"{indent}{k} = {wanted[k]}\n" for k in missing]
    return out


def main():
    if len(sys.argv) < 4:
        sys.exit(__doc__)
    path, user, group, skip = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
    wanted = {"force user": user, "force group": group}
    skip = {s.lower() for s in skip} | {"global"}

    with open(path, encoding="utf-8") as f:
        text = f.read()
    lines = text.splitlines(keepends=True)
    if lines and not lines[-1].endswith("\n"):
        lines[-1] += "\n"

    # Split into (header line or None, body lines).
    sections, current = [], [None, []]
    for line in lines:
        if HEADER.match(line):
            sections.append(current)
            current = [line, []]
        else:
            current[1].append(line)
    sections.append(current)

    out = []
    for header, body in sections:
        if header is None:
            out.extend(body)
            continue
        name = HEADER.match(header).group(1).strip().lower()
        out.append(header)
        out.extend(body if name in skip else fix_section(body, wanted))

    new = "".join(out)
    if new != text:
        with open(path, "w", encoding="utf-8") as f:
            f.write(new)
        print("changed")


if __name__ == "__main__":
    main()
