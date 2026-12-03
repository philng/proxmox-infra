"""`{{ name | resolves }}`: true when this computer can look the name up.

Used by group_vars/all/connection.yml to fall back to the LAN addresses when
the Tailscale (MagicDNS) names don't resolve here.
"""
import socket


def resolves(name):
    if not name:
        return False
    try:
        socket.getaddrinfo(str(name), None)
        return True
    except (socket.gaierror, UnicodeError, OSError):
        return False


class FilterModule:
    def filters(self):
        return {"resolves": resolves}
