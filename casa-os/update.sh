#!/bin/bash

set -euo pipefail

# Load shared functions
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../common/functions.sh" || { echo "Error: failed to load common/functions.sh" >&2; exit 1; }

require_root

log_step "Checking for CasaOS container updates..."

# 1. Identify the container ID
container_id=$(get_container_id_by_name "casaos")

if [ -z "$container_id" ]; then
    log_error "Could not find container 'casaos'."
    exit 1
fi

log_info "Identified Container ID: $container_id"

# 2. Execute update inside the container
log_step "Running apt update and upgrade inside container $container_id..."
container_apt "$container_id" update
container_apt "$container_id" upgrade -y

# 3. Specifically update CasaOS components if needed
# CasaOS usually updates via its own script or via apt if installed that way.
# The community script installs it via the official installer which uses a mix.
# But running the official update script is safer for CasaOS.
log_step "Running CasaOS update script..."
# Variables expand inside the container shell, not the host shell.
# shellcheck disable=SC2016
pct exec "$container_id" -- bash -c 'set -euo pipefail; tmp=$(mktemp); trap "rm -f $tmp" EXIT; curl -fsSL https://get.casaos.io/update -o "$tmp"; bash "$tmp"'

log_success "CasaOS update and synchronization process complete!"
