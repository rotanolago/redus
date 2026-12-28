#!/usr/bin/env bash
set -euo pipefail

DEFAULT_FAMILY_SLUG="${FAMILY_SLUG:-demo}"
DEFAULT_FAMILY_NAME="${FAMILY_NAME:-Demo Family}"
DEFAULT_ADMIN_EMAIL="${ADMIN_EMAIL:-admin@example.test}"

cleanup() {
  unset admin_password || true
}
trap cleanup EXIT

prompt_with_default() {
  local prompt_text="$1"
  local default_val="$2"
  local var_name="$3"
  local input=""

  printf '%s [%s]: ' "$prompt_text" "$default_val"
  IFS= read -r input
  if [ -z "$input" ]; then
    printf -v "$var_name" '%s' "$default_val"
  else
    printf -v "$var_name" '%s' "$input"
  fi
}

prompt_with_default "Family slug" "$DEFAULT_FAMILY_SLUG" FAMILY_SLUG
prompt_with_default "Family name" "$DEFAULT_FAMILY_NAME" FAMILY_NAME
prompt_with_default "Admin email" "$DEFAULT_ADMIN_EMAIL" ADMIN_EMAIL

printf 'Admin password (12-72 bytes): '
IFS= read -rs admin_password
printf '\n'

# Validate UTF-8 byte length (works on both macOS and Linux)
pass_bytes=$(printf '%s' "$admin_password" | wc -c | tr -d ' ')
if [ "$pass_bytes" -lt 12 ] || [ "$pass_bytes" -gt 72 ]; then
  printf 'Error: password must be 12-72 bytes (got %s).\n' "$pass_bytes" >&2
  exit 1
fi

printf '%s\n' "$admin_password" | \
  FAMILY_SLUG="$FAMILY_SLUG" \
  FAMILY_NAME="$FAMILY_NAME" \
  ADMIN_EMAIL="$ADMIN_EMAIL" \
  mix run --no-start -e 'Redus.Release.provision()'
