#!/usr/bin/env python3
"""Set the same options in every share of an smb.conf.

  smb-share-set.py <smb.conf> [--skip SHARE]... "key = value"...

Adds or corrects each option in every share section ([global] and shares
given with --skip are left alone). Prints "changed" when it rewrote the
file. Safe to re-run: a file that is already right is untouched. Used by
ansible/tasks/smb-normalize.yml on the repo copy of smb.conf.
"""
import re
import sys

HEADER = re.compile(r"^\s*\[([^\]]+)\]")
ANY_OPTION = re.compile(r"^(\s*)[A-Za-z][A-Za-z0-9 :_-]*=")


def fix_section(lines, wanted):
    """lines: the section's body lines. Returns the fixed body."""
    indent = "\t"
    for line in lines:
        m = ANY_OPTION.match(line)
        if m:
            indent = m.group(1) or "\t"
            break
    option = re.compile(
        r"^(\s*)(" + "|".join(re.escape(k) for k in wanted) + r")\s*=", re.IGNORECASE
    )
    out, seen = [], set()
    for line in lines:
        m = option.match(line)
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
    args = sys.argv[1:]
    if not args:
        sys.exit(__doc__)
    path, args = args[0], args[1:]
    skip, wanted = {"global"}, {}
    while args:
        arg = args.pop(0)
        if arg == "--skip" and args:
            skip.add(args.pop(0).strip().lower())
        elif "=" in arg:
            key, value = arg.split("=", 1)
            wanted[" ".join(key.split()).lower()] = value.strip()
        else:
            sys.exit(f"not an option: {arg!r}\n{__doc__}")
    if not wanted:
        sys.exit(__doc__)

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
