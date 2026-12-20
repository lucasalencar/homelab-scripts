#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../common/functions.sh
source "$SCRIPT_DIR/../common/functions.sh" || { echo "Error: failed to load common/functions.sh" >&2; exit 1; }

require_root

log_step "Checking for Pulse container updates..."

container_id=$(get_container_id_by_name "pulse")

if [ -z "$container_id" ]; then
    log_error "Could not find container 'pulse'. Run install.sh first."
    exit 1
fi

log_info "Identified Container ID: $container_id"

log_step "Running apt update and upgrade inside container $container_id..."
container_apt "$container_id" update
container_apt "$container_id" upgrade -y

# The community ct/pulse.sh dispatches on pveversion: on the host it
# creates a new container, inside the container it runs update_script().
# Running it on the host here would clone instead of update, so exec
# inside the existing container where it takes the update path.
log_step "Updating Pulse in place inside container $container_id..."
# Variables expand inside the container shell, not the host shell.
# shellcheck disable=SC2016
pct exec "$container_id" -- bash -c 'set -euo pipefail; tmp=$(mktemp); trap "rm -f $tmp" EXIT; curl -fsSL https://raw.githubusercontent.com/community-scripts/ProxmoxVE/main/ct/pulse.sh -o "$tmp"; bash "$tmp"'

log_success "Pulse update process complete!"

container_ip=$(get_container_ip "$container_id" 2>/dev/null || echo "")
if [ -n "$container_ip" ]; then
    log_info "Access: http://${container_ip}:7655"
fi
