#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../common/functions.sh
source "$SCRIPT_DIR/../common/functions.sh" || { echo "Error: failed to load common/functions.sh" >&2; exit 1; }
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh" || { echo "Error: failed to load adguard-home/lib.sh" >&2; exit 1; }

usage() {
  cat <<'EOF'
Usage: configure.sh [section...]

Sections:
  all        Configure everything (default)
  upstream   Upstream DNS servers
  rewrites   DNS rewrites for *.marx.home and AdGuard
  retention  Query log retention
  filters    Ad blocking filter lists

Examples:
  configure.sh                 # all sections
  configure.sh filters         # only filter lists
  configure.sh upstream retention
EOF
}

ADGUARD_QUERYLOG_RETENTION_DAYS="${ADGUARD_QUERYLOG_RETENTION_DAYS:-7}"
UPSTREAM_DNS=(
  "${ADGUARD_UPSTREAM_DNS:-https://security.cloudflare-dns.com/dns-query}"
)
DOMAIN_SUFFIX="marx.home"
FILTER_LISTS=(
  "AdGuard DNS filter|https://adguardteam.github.io/HostlistsRegistry/assets/filter_1.txt"
  "AdAway Default Blocklist|https://adguardteam.github.io/HostlistsRegistry/assets/filter_2.txt"
)

run_upstream=0
run_rewrites=0
run_retention=0
run_filters=0

if [ "$#" -eq 0 ]; then
  run_upstream=1
  run_rewrites=1
  run_retention=1
  run_filters=1
else
  for arg in "$@"; do
    case "$arg" in
      -h|--help)
        usage
        exit 0
        ;;
      all)
        run_upstream=1
        run_rewrites=1
        run_retention=1
        run_filters=1
        ;;
      upstream) run_upstream=1 ;;
      rewrites) run_rewrites=1 ;;
      retention) run_retention=1 ;;
      filters) run_filters=1 ;;
      *)
        log_error "Unknown section: $arg"
        usage >&2
        exit 1
        ;;
    esac
  done
fi

require_root

if [ "$run_retention" = "1" ]; then
  if ! [[ "$ADGUARD_QUERYLOG_RETENTION_DAYS" =~ ^[0-9]+$ ]] \
    || [ "$ADGUARD_QUERYLOG_RETENTION_DAYS" -lt 1 ] \
    || [ "$ADGUARD_QUERYLOG_RETENTION_DAYS" -gt 365 ]; then
    log_error "ADGUARD_QUERYLOG_RETENTION_DAYS must be an integer between 1 and 365."
    exit 1
  fi
  retention_ms=$(( ADGUARD_QUERYLOG_RETENTION_DAYS * 86400000 ))
fi

base=$(adguard_api_base) || exit 1
ADGUARD_IP="${base#http://}"
ADGUARD_IP="${ADGUARD_IP%:"$ADGUARD_PORT"}"
log_info "AdGuard Home container IP: $ADGUARD_IP"

CADDY_IP=""
if [ "$run_rewrites" = "1" ]; then
  caddy_id=$(get_container_id_by_name "caddy" || true)
  if [ -z "$caddy_id" ]; then
    log_error "Caddy container not found. Install Caddy first."
    exit 1
  fi
  CADDY_IP=$(get_container_ip "$caddy_id" || true)
  if [ -z "$CADDY_IP" ]; then
    log_error "Could not determine Caddy container IP."
    exit 1
  fi
  log_info "Caddy container IP: $CADDY_IP"
fi

work_dir=$(mktemp -d)
trap 'rm -rf "$work_dir"' EXIT

api_get() {
  local path="$1"
  local out_file="$2"
  curl -s -o "$out_file" -w "%{http_code}" \
    -b "$ADGUARD_COOKIE_FILE" \
    "${base}${path}" || true
}

api_send() {
  local method="$1"
  local path="$2"
  local payload="$3"
  curl -s -o /dev/null -w "%{http_code}" \
    -X "$method" "${base}${path}" \
    -H "Content-Type: application/json" \
    -b "$ADGUARD_COOKIE_FILE" \
    -d "$payload" || true
}

configure_upstream_dns() {
  local info_file="$work_dir/dns_info.json"
  local http_code desired payload
  http_code=$(api_get "/control/dns_info" "$info_file")
  if [ "$http_code" != "200" ]; then
    log_error "Failed to read DNS config (HTTP $http_code)."
    return 1
  fi
  if ! jq -e . "$info_file" >/dev/null 2>&1; then
    log_error "Invalid DNS config response."
    return 1
  fi

  desired=$(printf '%s\n' "${UPSTREAM_DNS[@]}" | jq -R . | jq -c -s .)
  if jq -e --argjson desired "$desired" \
    '.upstream_dns == $desired and (.upstream_dns_file // "") == ""' \
    "$info_file" >/dev/null; then
    log_info "Upstream DNS already configured."
    return 0
  fi

  payload=$(jq -n --argjson upstream "$desired" \
    '{upstream_dns: $upstream, upstream_dns_file: ""}')
  http_code=$(api_send POST "/control/dns_config" "$payload")
  if [ "$http_code" != "200" ]; then
    log_error "Failed to update upstream DNS (HTTP $http_code)."
    return 1
  fi
  log_success "Upstream DNS configured:"
  printf '  %s\n' "${UPSTREAM_DNS[@]}"
}

ensure_rewrite() {
  local list_file="$1"
  local domain="$2"
  local answer="$3"
  local existing current_answer current_enabled http_code payload
  existing=$(jq -c --arg domain "$domain" \
    'first(.[]? | select(.domain == $domain)) // empty' "$list_file")
  if [ -n "$existing" ]; then
    current_answer=$(jq -r '.answer' <<< "$existing")
    current_enabled=$(jq -r 'if .enabled == false then "false" else "true" end' <<< "$existing")
    if [ "$current_answer" = "$answer" ] && [ "$current_enabled" = "true" ]; then
      log_info "DNS rewrite already configured: $domain -> $answer"
      return 0
    fi
    payload=$(jq -n --arg old_domain "$domain" --arg old_answer "$current_answer" \
      --arg domain "$domain" --arg answer "$answer" \
      '{target: {domain: $old_domain, answer: $old_answer},
        update: {domain: $domain, answer: $answer, enabled: true}}')
    http_code=$(api_send PUT "/control/rewrite/update" "$payload")
    if [ "$http_code" != "200" ]; then
      log_error "Failed to update DNS rewrite $domain (HTTP $http_code)."
      return 1
    fi
    log_success "DNS rewrite updated: $domain -> $answer"
    return 0
  fi

  payload=$(jq -n --arg domain "$domain" --arg answer "$answer" \
    '{domain: $domain, answer: $answer, enabled: true}')
  http_code=$(api_send POST "/control/rewrite/add" "$payload")
  if [ "$http_code" != "200" ]; then
    log_error "Failed to add DNS rewrite $domain (HTTP $http_code)."
    return 1
  fi
  log_success "DNS rewrite added: $domain -> $answer"
}

configure_rewrites() {
  local settings_file="$work_dir/rewrite_settings.json"
  local list_file="$work_dir/rewrites.json"
  local http_code
  http_code=$(api_get "/control/rewrite/settings" "$settings_file")
  if [ "$http_code" != "200" ]; then
    log_error "Failed to read DNS rewrite settings (HTTP $http_code)."
    return 1
  fi
  if ! jq -e . "$settings_file" >/dev/null 2>&1; then
    log_error "Invalid DNS rewrite settings response."
    return 1
  fi
  if ! jq -e '.enabled == true' "$settings_file" >/dev/null; then
    http_code=$(api_send PUT "/control/rewrite/settings/update" '{"enabled": true}')
    if [ "$http_code" != "200" ]; then
      log_error "Failed to enable DNS rewrites (HTTP $http_code)."
      return 1
    fi
    log_success "DNS rewrites enabled."
  else
    log_info "DNS rewrite settings already enabled."
  fi

  http_code=$(api_get "/control/rewrite/list" "$list_file")
  if [ "$http_code" != "200" ]; then
    log_error "Failed to read DNS rewrites (HTTP $http_code)."
    return 1
  fi
  if ! jq -e 'type == "array"' "$list_file" >/dev/null 2>&1; then
    log_error "Invalid DNS rewrite list response."
    return 1
  fi

  ensure_rewrite "$list_file" "*.${DOMAIN_SUFFIX}" "$CADDY_IP" || return 1
  ensure_rewrite "$list_file" "adguard.${DOMAIN_SUFFIX}" "$ADGUARD_IP" || return 1
}

configure_querylog_retention() {
  local config_file="$work_dir/querylog_config.json"
  local http_code payload
  http_code=$(api_get "/control/querylog/config" "$config_file")
  if [ "$http_code" != "200" ]; then
    log_error "Failed to read query log config (HTTP $http_code)."
    return 1
  fi
  if ! jq -e . "$config_file" >/dev/null 2>&1; then
    log_error "Invalid query log config response."
    return 1
  fi

  if jq -e --argjson interval "$retention_ms" '.interval == $interval' \
    "$config_file" >/dev/null; then
    log_info "Query log retention already set to ${ADGUARD_QUERYLOG_RETENTION_DAYS}d."
    return 0
  fi

  payload=$(jq --argjson interval "$retention_ms" '.interval = $interval' "$config_file")
  http_code=$(api_send PUT "/control/querylog/config/update" "$payload")
  if [ "$http_code" != "200" ]; then
    log_error "Failed to update query log retention (HTTP $http_code)."
    return 1
  fi
  log_success "Query log retention set to ${ADGUARD_QUERYLOG_RETENTION_DAYS}d."
}

configure_filters() {
  local status_file="$work_dir/filtering_status.json"
  local http_code interval payload entry name url existing enabled current_name
  http_code=$(api_get "/control/filtering/status" "$status_file")
  if [ "$http_code" != "200" ]; then
    log_error "Failed to read filtering config (HTTP $http_code)."
    return 1
  fi
  if ! jq -e 'type == "object"' "$status_file" >/dev/null 2>&1; then
    log_error "Invalid filtering config response."
    return 1
  fi

  if jq -e '.enabled == true' "$status_file" >/dev/null; then
    log_info "Filtering already enabled."
  else
    interval=$(jq -r '.interval // 24' "$status_file")
    if ! [[ "$interval" =~ ^[0-9]+$ ]] || [ "$interval" -lt 1 ]; then
      interval=24
    fi
    payload=$(jq -n --argjson interval "$interval" \
      '{enabled: true, interval: $interval}')
    http_code=$(api_send POST "/control/filtering/config" "$payload")
    if [ "$http_code" != "200" ]; then
      log_error "Failed to enable filtering (HTTP $http_code)."
      return 1
    fi
    log_success "Ad blocking filtering enabled (update interval ${interval}h)."
  fi

  for entry in "${FILTER_LISTS[@]}"; do
    name="${entry%%|*}"
    url="${entry#*|}"
    existing=$(jq -c --arg url "$url" \
      'first(.filters[]? | select(.url == $url)) // empty' "$status_file")
    if [ -z "$existing" ]; then
      payload=$(jq -n --arg name "$name" --arg url "$url" \
        '{name: $name, url: $url, whitelist: false}')
      http_code=$(api_send POST "/control/filtering/add_url" "$payload")
      if [ "$http_code" != "200" ]; then
        log_error "Failed to add filter list '$name' (HTTP $http_code)."
        return 1
      fi
      log_success "Filter list added: $name"
      continue
    fi

    enabled=$(jq -r 'if .enabled == true then "true" else "false" end' <<< "$existing")
    current_name=$(jq -r '.name // ""' <<< "$existing")
    if [ "$enabled" = "true" ] && [ "$current_name" = "$name" ]; then
      log_info "Filter list already configured: $name"
      continue
    fi

    payload=$(jq -n --arg old_url "$url" --arg name "$name" --arg url "$url" \
      '{data: {enabled: true, name: $name, url: $url}, url: $old_url, whitelist: false}')
    http_code=$(api_send POST "/control/filtering/set_url" "$payload")
    if [ "$http_code" != "200" ]; then
      log_error "Failed to update filter list '$name' (HTTP $http_code)."
      return 1
    fi
    log_success "Filter list updated: $name"
  done
}

adguard_login "$base" || exit 1

if [ "$run_upstream" = "1" ]; then
  log_step "Configuring upstream DNS..."
  configure_upstream_dns || exit 1
fi

if [ "$run_rewrites" = "1" ]; then
  log_step "Configuring DNS rewrites..."
  configure_rewrites || exit 1
fi

if [ "$run_retention" = "1" ]; then
  log_step "Configuring query log retention..."
  configure_querylog_retention || exit 1
fi

if [ "$run_filters" = "1" ]; then
  log_step "Configuring blocklists..."
  configure_filters || exit 1
fi

log_success "AdGuard Home configuration complete!"
