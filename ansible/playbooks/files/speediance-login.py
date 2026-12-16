"""Sign speediance-mcp in without a terminal (playbooks/workout.yml).

    python3 -I speediance-login.py --email EMAIL [other `speediance-mcp login` flags] < password

`speediance-mcp login` asks for the password with getpass, which reads the
terminal whenever there is one (pct exec can give it one), so a password on
stdin is ignored and the login waits forever. This reads the first line of
stdin as the password instead, then runs the same login.
"""

import getpass
import sys

from speediance_mcp import cli


def _password_from_stdin(prompt: str = "Password: ", stream=None) -> str:
    line = sys.stdin.readline()
    if not line:
        raise EOFError("no password on stdin")
    return line.rstrip("\r\n")


def main() -> int:
    if "--email" not in sys.argv[1:]:
        print(__doc__, file=sys.stderr)
        return 2
    getpass.getpass = _password_from_stdin
    return cli.main(["login", *sys.argv[1:]])


if __name__ == "__main__":
    sys.exit(main())
