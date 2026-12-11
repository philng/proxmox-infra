#!/usr/bin/env bash
# Install one of Philip's pinned tools for the current user (no root), at the
# version and checksums in ansible/inventory/group_vars/all/tools.yml. Safe
# to re-run: an installed version is left alone.
#
#   scripts/install-tool.sh bws-kit        # bws-kit + the bws CLI it pins
#   scripts/install-tool.sh drive-backup   # drive-backup + the rclone it pins
#
# Both land in ~/.local/bin. install.sh itself is checked against its pinned
# SHA-256 before it runs, and checks the release archive the same way.
set -euo pipefail

tool=${1:-}
case $tool in
  bws-kit) var=bws_kit ;;
  drive-backup) var=drive_backup ;;
  *) sed -n '2,11p' "$0" >&2; exit 2 ;;
esac

repo="$(cd "$(dirname "$0")/.." && pwd)"
pins="$repo/ansible/inventory/group_vars/all/tools.yml"
pin() { sed -n -E "s/^$1:[[:space:]]*\"?([^\"#[:space:]]*)\"?.*/\1/p" "$pins" | head -1; }
version=$(pin "${var}_version")
sum=$(pin "${var}_sha256")
install_sum=$(pin "${var}_install_sha256")
[[ -n "$version" && -n "$sum" && -n "$install_sum" ]] \
  || { echo "ERROR: $tool isn't pinned yet (version and both checksums in $pins)" >&2; exit 1; }

bin="$HOME/.local/bin"
export PATH="$bin:$PATH"
if [[ "$("$bin/$tool" --version 2>/dev/null || true)" == "$tool $version" ]]; then
  echo "$tool $version: already installed"
  exit 0
fi

sha256() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
curl -fsSL -o "$tmp/install.sh" "https://raw.githubusercontent.com/philng/$tool/v$version/install.sh"
got=$(sha256 "$tmp/install.sh")
[[ "$got" == "$install_sum" ]] \
  || { echo "ERROR: $tool install.sh checksum mismatch: got $got, want $install_sum" >&2; exit 1; }
sh "$tmp/install.sh" "$version" --sha256 "$sum"
