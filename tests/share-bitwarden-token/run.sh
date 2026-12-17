#!/usr/bin/env bash
# Offline test of scripts/share-bitwarden-token.sh, on a fresh home folder,
# with a fake `bws` (no Bitwarden, no network) and the real pinned bws-kit:
# preview, a real run, and a re-run that changes nothing. Runs in CI and
# pre-commit.
set -euo pipefail
src="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="$PATH:$HOME/.local/bin"
command -v bws-kit >/dev/null || { echo "bws-kit not found: run scripts/bootstrap.sh" >&2; exit 1; }
bwskit=$(command -v bws-kit)

t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/repo/scripts/lib" "$t/bin" "$t/home"
cp "$src/scripts/share-bitwarden-token.sh" "$t/repo/scripts/"
cp "$src/scripts/lib/ask.sh" "$t/repo/scripts/lib/"
ln -s "$bwskit" "$t/bin/bws-kit"

P=11111111-1111-1111-1111-111111111111 # proxmox-infra
U=22222222-2222-2222-2222-222222222222 # unifi-infra
D=33333333-3333-3333-3333-333333333333 # drive-backup
cat >"$t/bin/bws" <<FAKE
#!/usr/bin/env bash
# Fake bws: what each token sees.
proj() { printf '{"id":"%s","name":"%s"}' "\$1" "\$2"; }
case "\$1 \$2" in
  "project list")
    case \$BWS_ACCESS_TOKEN in
      shared)  echo "[\$(proj $P proxmox-infra),\$(proj $U unifi-infra),\$(proj $D drive-backup)]" ;;
      partial) echo "[\$(proj $P proxmox-infra)]" ;;
      old)     echo "[\$(proj $U unifi-infra),\$(proj $D drive-backup)]" ;;
      *) echo "401 invalid_client" >&2; exit 1 ;;
    esac ;;
  "secret list")
    [[ \$BWS_ACCESS_TOKEN == shared || (\$BWS_ACCESS_TOKEN == old && \$3 != $P) ]] || { echo "404" >&2; exit 1; }
    if [[ \$3 == $P && -n "\${FAKE_WINDOW:-}" ]]; then
      echo "[{\"key\":\"claude/window-drive-backup-token\",\"value\":\"\$FAKE_WINDOW\"}]"
    else
      echo "[]"
    fi ;;
  *) echo "fake bws: unexpected \$*" >&2; exit 1 ;;
esac
FAKE
chmod +x "$t/bin/bws"

run() { # expected-exit, then args; output in $out
  local want=$1 rc; shift
  set +e
  out=$(env -i PATH="$t/bin:/usr/bin:/bin" HOME="$t/home" XDG_CONFIG_HOME="$t/home/.config" \
    ${FAKE_WINDOW:+FAKE_WINDOW=$FAKE_WINDOW} ${ASK_YES:+ASK_YES=$ASK_YES} ASK_NONINTERACTIVE=1 \
    bash "$t/repo/scripts/share-bitwarden-token.sh" "$@" 2>&1)
  rc=$?
  set -e
  [[ $rc == "$want" ]] || { echo "FAIL: exit $rc, wanted $want, for: $*"; echo "$out"; exit 1; }
}
expect() { grep -qF -- "$1" <<<"$out" || { echo "FAIL: missing \"$1\""; echo "$out"; exit 1; }; }
refuse() { ! grep -qF -- "$1" <<<"$out" || { echo "FAIL: unexpected \"$1\""; echo "$out"; exit 1; }; }
saved() { sed -n "s/^BWS_ACCESS_TOKEN=\"\{0,1\}\([^\"]*\)\"\{0,1\}$/\1/p" "$t/home/.config/$1/bws.env"; }
sums() { cat "$t/home/.config"/*/bws.env "$t/repo/.env" | cksum; }

# No unifi-infra and no own login on this computer: nothing to switch.
printf 'BWS_ACCESS_TOKEN="shared"\nBWS_PROJECT_ID="%s"\n' "$P" >"$t/repo/.env"
run 0
expect "Not set up on this computer"
expect "Everything on this computer uses the shared"

# The account can't see unifi-infra yet: says the web step, changes nothing.
mkdir -p "$t/home/.config/unifi-infra" "$t/home/.config/bws-kit"
printf 'BWS_ACCESS_TOKEN=old\nBWS_PROJECT_ID=%s\n' "$U" >"$t/home/.config/unifi-infra/bws.env"
printf 'BWS_ACCESS_TOKEN=old\n' >"$t/home/.config/bws-kit/bws.env"
printf 'BWS_ACCESS_TOKEN="partial"\nBWS_PROJECT_ID="%s"\n' "$P" >"$t/repo/.env"
before=$(sums)
run 0
expect "unifi-infra: no access"
expect 'add "homelab-infra" with'
[[ "$(sums)" == "$before" ]] || { echo "FAIL: changed something without access"; exit 1; }

# Preview: reports, changes nothing.
printf 'BWS_ACCESS_TOKEN="shared"\nBWS_PROJECT_ID="%s"\n' "$P" >"$t/repo/.env"
before=$(sums)
run 0 --check
expect "Would switch it"
expect "Keep the unifi-infra"
[[ "$(sums)" == "$before" ]] || { echo "FAIL: --check changed something"; exit 1; }

# Without a person and without ASK_YES it stops (NEEDS YOU), changing nothing.
run 3
expect "NEEDS YOU"
[[ "$(sums)" == "$before" ]] || { echo "FAIL: changed something without a yes"; exit 1; }

# Real run: both logins switch to the shared token; the old window token is flagged.
FAKE_WINDOW=old ASK_YES=1 run 0
expect "Switched; Bitwarden accepts it for unifi-infra"
expect "Switched; Bitwarden accepts it for drive-backup"
expect "probably the old unifi-infra account's"
[[ "$(saved unifi-infra)" == shared && "$(saved bws-kit)" == shared ]] || { echo "FAIL: not switched"; exit 1; }
grep -q "^BWS_PROJECT_ID=$U" "$t/home/.config/unifi-infra/bws.env" || { echo "FAIL: unifi-infra's project changed"; exit 1; }

# Re-run: nothing changes; with the window token replaced, the old account can go.
after=$(sums)
FAKE_WINDOW=window-token ASK_YES=1 run 0
expect "Already uses the shared token"
refuse "Switched"
expect "delete the old one in the web app"
[[ "$(sums)" == "$after" ]] || { echo "FAIL: the re-run changed something"; exit 1; }

echo "share-bitwarden-token: all checks passed"
