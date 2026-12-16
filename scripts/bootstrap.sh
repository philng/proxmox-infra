#!/usr/bin/env bash
# First-time (and any-time) setup of this repo's toolchain. Safe to re-run.
#
#   scripts/bootstrap.sh                  # everything
#   scripts/bootstrap.sh --no-shell-hook  # don't touch your shell rc file
#   scripts/bootstrap.sh --no-bitwarden   # skip the Bitwarden step
#   scripts/bootstrap.sh --eu             # Bitwarden EU cloud
#
# 1. Installs mise if it's missing (Homebrew on macOS if you have it,
#    otherwise the official installer into ~/.local/bin). Nothing else is
#    installed system-wide.
# 2. Installs the pinned tools from mise.toml (tofu, jq, bw, Python), then
#    Ansible, pre-commit and the Ansible collections into .venv/ and
#    .ansible/ in this repo, and the git pre-commit hooks. Then bws-kit (with
#    the bws CLI) and drive-backup (with rclone) into ~/.local/bin, at the
#    versions pinned in ansible/inventory/group_vars/all/tools.yml.
# 3. Adds the mise shell hook to your rc file once, so the tools are on PATH
#    whenever you're inside this repo (and only then).
# 4. Runs scripts/setup-bitwarden.sh (interactive terminals only): .env,
#    the Bitwarden project and the secrets this repo needs.
set -euo pipefail

shell_hook=1
bitwarden=1
bw_args=()
for arg in "$@"; do
  case $arg in
    --no-shell-hook) shell_hook=0 ;;
    --no-bitwarden) bitwarden=0 ;;
    --eu) bw_args+=(--eu) ;;
    -h | --help) sed -n '2,19p' "$0"; exit 0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

repo="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck disable=SC1091 # scripts/lib/ask.sh
. "$repo/scripts/lib/ask.sh"
cd "$repo"
step() { printf '\n==> %s\n' "$*"; }

# --- 1. mise ---------------------------------------------------------------
orig_path=$PATH
export PATH="$HOME/.local/bin:$PATH"
if command -v mise >/dev/null; then
  step "mise already installed: $(mise --version)"
else
  step "Installing mise"
  if [[ "$(uname -s)" == Darwin ]] && command -v brew >/dev/null; then
    brew install mise
  else
    command -v curl >/dev/null || { echo "curl is required to install mise" >&2; exit 1; }
    curl -fsSL https://mise.run | sh
  fi
  command -v mise >/dev/null || { echo "mise installed but not on PATH" >&2; exit 1; }
fi

# --- 2. Tools --------------------------------------------------------------
step "Installing pinned tools (mise.toml)"
mise trust --quiet "$repo/mise.toml"
mise install

# .venv is tied to the Python it was made with. When mise.toml moves to a
# new Python minor version, start .venv over (it only holds what the next
# step installs); mise makes it again from the pinned Python.
want_py="$(mise current python 2>/dev/null || true)"
have_py="$(sed -n 's/^version[_a-z]* *= *//p' .venv/pyvenv.cfg 2>/dev/null | head -1 || true)"
if [[ -n "$want_py" && -n "$have_py" && "${have_py%.*}" != "${want_py%.*}" ]]; then
  step "Recreating .venv for Python $want_py (was $have_py)"
  rm -rf .venv
fi

step "Installing Ansible, pre-commit and collections into the repo"
mise run setup

step "Installing bws-kit and drive-backup (pinned, ~/.local/bin)"
"$repo/scripts/install-tool.sh" bws-kit
"$repo/scripts/install-tool.sh" drive-backup

# --- 3. Shell hook ---------------------------------------------------------
if ((shell_hook)); then
  # shellcheck disable=SC2016  # the hook line must stay literal
  case "$(basename "${SHELL:-bash}")" in
    zsh) rc="$HOME/.zshrc" line='eval "$(mise activate zsh)"' ;;
    bash) rc="$HOME/.bashrc" line='eval "$(mise activate bash)"' ;;
    fish) rc="$HOME/.config/fish/config.fish" line='mise activate fish | source' ;;
    *) rc="" ;;
  esac
  if [[ -z "$rc" ]]; then
    step "Unknown shell ${SHELL:-}: add the mise hook yourself (https://mise.jdx.dev)"
  elif grep -qs 'mise activate' "$rc"; then
    step "Shell hook already in $rc"
  else
    step "Adding the mise shell hook to $rc"
    mkdir -p "$(dirname "$rc")"
    printf '\n# mise: per-directory tool versions (added by proxmox-infra bootstrap)\n%s\n' "$line" >>"$rc"
    new_terminal=1
  fi
  # bws-kit and drive-backup live in ~/.local/bin and are used outside this
  # repo too (drive-backup setup), so that folder must be on PATH everywhere.
  case ":$orig_path:" in
    *":$HOME/.local/bin:"*) ;;
    *)
      if [[ -n "$rc" ]] && ! grep -qs 'proxmox-infra bootstrap: ~/.local/bin' "$rc"; then
        step "Adding ~/.local/bin to PATH in $rc"
        mkdir -p "$(dirname "$rc")"
        # shellcheck disable=SC2016  # these lines must stay literal
        if [[ "$rc" == *config.fish ]]; then
          pline='fish_add_path -g $HOME/.local/bin'
        else
          pline='export PATH="$HOME/.local/bin:$PATH"'
        fi
        printf '\n# proxmox-infra bootstrap: ~/.local/bin (bws-kit, drive-backup)\n%s\n' "$pline" >>"$rc"
        new_terminal=1
      fi
      ;;
  esac
fi

# --- 4. Bitwarden -----------------------------------------------------------
if ((bitwarden)) && ask_can_prompt; then
  step "Bitwarden"
  mise exec -- "$repo/scripts/setup-bitwarden.sh" ${bw_args[@]+"${bw_args[@]}"}
elif [[ ! -f .env ]]; then
  cp .env.example .env
  chmod 600 .env
  step "Created .env. Run scripts/setup-bitwarden.sh to fill it in (docs/BITWARDEN.md)."
fi

# --- Done ------------------------------------------------------------------
step "Versions"
mise run versions

echo
echo "Setup complete."
if [[ "${new_terminal:-0}" == 1 ]]; then
  echo "Open a new terminal (or run: exec \$SHELL) so the tools are on PATH in this repo."
elif ((!shell_hook)); then
  echo "No shell hook: prefix commands with 'mise exec --', e.g. mise exec -- tofu version"
fi
