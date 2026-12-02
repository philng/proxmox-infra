#!/usr/bin/env bash
# `tofu validate` without credentials or state, safe for pre-commit and CI.
# Runs on a temp copy so it never touches tofu/.terraform or real state.
# imports.tf is left out until guests.tf exists, because import blocks that
# point at not-yet-generated resources do not validate.
set -euo pipefail
src="$(cd "$(dirname "$0")/../tofu" && pwd)"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

cp "$src"/*.tf "$tmp"/
[[ -f "$src/.terraform.lock.hcl" ]] && cp "$src/.terraform.lock.hcl" "$tmp"/
[[ -f "$src/guests.tf" ]] || rm -f "$tmp/imports.tf"

cd "$tmp"
tofu init -backend=false -input=false >/dev/null
tofu validate
