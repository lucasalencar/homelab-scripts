#!/usr/bin/env bash

# Script to update Proxmox VE
# Updates repositories and installed packages

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../common/functions.sh" || { echo "Error: failed to load common/functions.sh" >&2; exit 1; }

log_step "Starting Proxmox VE update"

require_root

log_step "Updating package list..."
apt_get_noninteractive update

log_step "Updating installed packages..."
apt_get_noninteractive dist-upgrade -y

log_step "Cleaning up unnecessary packages..."
apt_get_noninteractive autoremove -y
apt_get_noninteractive autoclean

log_success "Update completed successfully!"
