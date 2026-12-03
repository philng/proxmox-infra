#!/usr/bin/env bash
# `tofu validate` without credentials or state, safe for pre-commit and CI.
# Runs on a temp copy so it never touches tofu/.terraform or real state.
# imports.tf (written by adopt-guests.sh) is left out until guests.tf exists, because import blocks that
# point at not-yet-generated resources do not validate.
set -euo pipefail
src="$(cd "$(dirname "$0")/../tofu" && pwd)"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

# Keep the repo layout: tofu reads ../ansible/inventory/group_vars.
mkdir -p "$tmp/tofu" "$tmp/ansible/inventory"
cp "$src"/*.tf "$tmp/tofu"/
[[ -f "$src/.terraform.lock.hcl" ]] && cp "$src/.terraform.lock.hcl" "$tmp/tofu"/
[[ -f "$src/guests.tf" ]] || rm -f "$tmp/tofu/imports.tf"
cp -r "$src/../ansible/inventory/group_vars" "$tmp/ansible/inventory"/

cd "$tmp/tofu"
export TF_VAR_state_passphrase="validate-only-not-a-real-passphrase"
tofu init -backend=false -input=false >/dev/null
tofu validate
