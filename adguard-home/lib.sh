#!/bin/bash
# Shared AdGuard Home helpers.
# Sourced by setup scripts AFTER common/functions.sh.
# Not executed directly.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../common/functions.sh
source "$SCRIPT_DIR/../common/functions.sh" || { echo "Error: failed to load common/functions.sh" >&2; exit 1; }

ADGUARD_PORT="${ADGUARD_PORT:-80}"
ADGUARD_COOKIE_FILE="${ADGUARD_COOKIE_FILE:-/tmp/adguard_cookies.txt}"

# Prints the AdGuard Home API base URL by resolving the container IP.
# Usage: base=$(adguard_api_base) || exit 1
adguard_api_base() {
  local container_id container_ip
  container_id=$(get_container_id_by_name "adguard" || true)
  if [ -z "$container_id" ]; then
    log_error "AdGuard container not found."
    return 1
  fi
  container_ip=$(get_container_ip "$container_id" || true)
  if [ -z "$container_ip" ]; then
    log_error "Could not determine AdGuard container IP."
    return 1
  fi
  printf 'http://%s:%s\n' "$container_ip" "$ADGUARD_PORT"
}

# Logs in to AdGuard Home, reusing a valid cookie session when present.
# Usage: adguard_login "$base" || exit 1
adguard_login() {
  local base="${1:-}"
  if [ -z "$base" ]; then
    log_error "adguard_login: missing API base URL"
    return 1
  fi

  if [ -f "$ADGUARD_COOKIE_FILE" ]; then
    local session_http
    session_http=$(curl -s -o /dev/null -w "%{http_code}" \
      -b "$ADGUARD_COOKIE_FILE" \
      "${base}/control/status" || true)
    if [ "$session_http" = "200" ]; then
      log_info "Reusing existing AdGuard Home session."
      return 0
    fi
  fi

  local username password payload_file login_http
  read -rp "AdGuard Home username: " username
  read -rsp "AdGuard Home password: " password
  echo

  payload_file=$(mktemp)
  chmod 600 "$payload_file"
  printf '{"name":%s,"password":%s}\n' \
    "$(printf '%s' "$username" | jq -Rs .)" \
    "$(printf '%s' "$password" | jq -Rs .)" > "$payload_file"

  login_http=$(curl -s -o /dev/null -w "%{http_code}" \
    -X POST "${base}/control/login" \
    -H "Content-Type: application/json" \
    -d "@${payload_file}" \
    -c "$ADGUARD_COOKIE_FILE" || true)
  rm -f "$payload_file"

  if [ "$login_http" != "200" ]; then
    log_error "Login failed (HTTP $login_http). Check username/password."
    return 1
  fi
}
