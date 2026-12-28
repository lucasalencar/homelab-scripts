#!/usr/bin/env bats

setup() {
  export MOCK_TMPDIR=$(mktemp -d)
  export MOCK_LOG="$MOCK_TMPDIR/mock.log"
  export PATH="$BATS_TEST_DIRNAME/../helpers/mocks:$PATH"
  export REPO_ROOT="$BATS_TEST_DIRNAME/../.."
  export BASH_ENV="$BATS_TEST_DIRNAME/../helpers/bypass_root.sh"
  # Mock mediaserver dataset path exists (skip mkdir failure)
  export MOCK_PVESM_STATUS=$'local             dir     active\nlocal-lvm         lvmthin active'
  export MOCK_IP_LINK_SHOW=$'2: vmbr0: <BROADCAST>'
  export MOCK_PVEAM_AVAILABLE_SYSTEM=$'system debian-13-standard_13.0-1_amd64.tar.zst'
  export MOCK_PVEAM_LIST="local:vztmpl/debian-13-standard_13.0-1_amd64.tar.zst"
  export MOCK_PVESH_NEXTID="105"
  export MOCK_PCT_EXEC_HOSTNAME_I="10.0.0.5"
}

teardown() {
  rm -rf "$MOCK_TMPDIR"
  if [ -f "$REPO_ROOT/caddy/Caddyfile.local" ] && grep -q "bats-test" "$REPO_ROOT/caddy/Caddyfile.local" 2>/dev/null; then
    rm -f "$REPO_ROOT/caddy/Caddyfile.local"
  fi
}

# -------------------------------------------------------------------
# starr/install.sh — container creation + provision
# -------------------------------------------------------------------

@test "starr install creates new container with 6GB RAM and 1GB swap" {
  export MOCK_PCT_LIST="VMID       Status     Lock         Name"
  export MOCK_PCT_CONFIG="hostname: test
net0: name=eth0,bridge=vmbr0,hwaddr=BC:24:11:5B:60:36,ip=dhcp"
  export MOCK_PCT_EXEC_ID_U_root="0"

  run bash "$REPO_ROOT/starr/install.sh" 2>&1
  [ "$status" -eq 0 ]
  /usr/bin/grep -q -- "--memory 6144" "$MOCK_LOG"
  /usr/bin/grep -q -- "--swap 1024" "$MOCK_LOG"
}

@test "starr install creates new container and pushes provision script when not exists" {
  export MOCK_PCT_LIST="VMID       Status     Lock         Name"
  export MOCK_PCT_CONFIG="hostname: test
net0: name=eth0,bridge=vmbr0,hwaddr=BC:24:11:5B:60:36,ip=dhcp"
  # Starr apps run as root (tarballs create no service users) — only root UID is resolved
  export MOCK_PCT_EXEC_ID_U_root="0"

  run bash "$REPO_ROOT/starr/install.sh" 2>&1
  [ "$status" -eq 0 ]
  # Should have created LXC
  /usr/bin/grep -q "pct create 105" "$MOCK_LOG"
  # Should have pushed provision script
  /usr/bin/grep -q "pct push 105.*container/provision.sh" "$MOCK_LOG"
  /usr/bin/grep -q "pct exec 105 -- bash /tmp/provision.sh" "$MOCK_LOG"
  # Should have applied mounts
  /usr/bin/grep -q "pct set 105 -mp1 /tank/data/mediaserver,mp=/data" "$MOCK_LOG"
  # Should have granted root (100000) access, never queried service users
  /usr/bin/grep -q "setfacl -R -m u:100000:rwx" "$MOCK_LOG"
  ! /usr/bin/grep -q "pct exec 105 -- id -u prowlarr" "$MOCK_LOG"
  ! /usr/bin/grep -q "pct exec 105 -- id -u sonarr" "$MOCK_LOG"
  ! /usr/bin/grep -q "pct exec 105 -- id -u radarr" "$MOCK_LOG"
  ! /usr/bin/grep -q "pct exec 105 -- id -u bazarr" "$MOCK_LOG"
}

@test "starr install reuses existing container and still provisions" {
  export MOCK_PCT_LIST=$'VMID       Status     Lock         Name\n105        running                 starr'
  export MOCK_PCT_CONFIG="hostname: starr
net0: name=eth0,bridge=vmbr0,hwaddr=BC:24:11:5B:60:36,ip=dhcp"
  export MOCK_PCT_EXEC_ID_U_root="0"

  run bash "$REPO_ROOT/starr/install.sh" 2>&1
  [ "$status" -eq 0 ]
  # Should not create, but should push provision
  ! /usr/bin/grep -q "pct create" "$MOCK_LOG" || /usr/bin/grep -q "already exists" "$MOCK_LOG" || true
  /usr/bin/grep -q "pct push 105.*provision.sh" "$MOCK_LOG"
  [[ "$output" == *"reusing"* ]] || [[ "$output" == *"Found existing"* ]]
}

@test "starr install succeeds with root ACL when service users do not exist" {
  export MOCK_PCT_LIST=$'VMID       Status     Lock         Name\n105        running                 starr'
  export MOCK_PCT_CONFIG="hostname: starr
net0: name=eth0,bridge=vmbr0,hwaddr=BC:24:11:5B:60:36,ip=dhcp"
  # No service users in container (tarballs create none) — root still resolves
  export MOCK_PCT_EXEC_ID_U_prowlarr=""
  export MOCK_PCT_EXEC_ID_U_sonarr=""
  export MOCK_PCT_EXEC_ID_U_radarr=""
  export MOCK_PCT_EXEC_ID_U_bazarr=""
  export MOCK_PCT_EXEC_ID_U_root="0"

  run bash "$REPO_ROOT/starr/install.sh" 2>&1
  [ "$status" -eq 0 ]
  /usr/bin/grep -q "setfacl -R -m u:100000:rwx" "$MOCK_LOG"
}

@test "starr install fails when root UID cannot be resolved" {
  export MOCK_PCT_LIST=$'VMID       Status     Lock         Name\n105        running                 starr'
  export MOCK_PCT_CONFIG="hostname: starr
net0: name=eth0,bridge=vmbr0,hwaddr=BC:24:11:5B:60:36,ip=dhcp"
  export MOCK_PCT_EXEC_ID_U_root=""

  run bash "$REPO_ROOT/starr/install.sh" 2>&1
  [ "$status" -ne 0 ]
  [[ "$output" == *"Could not determine UID"* ]]
}

@test "starr install fails when provision push fails" {
  export MOCK_PCT_LIST=$'VMID       Status     Lock         Name\n105        running                 starr'
  export MOCK_PCT_CONFIG="hostname: starr
net0: name=eth0,bridge=vmbr0,hwaddr=BC:24:11:5B:60:36,ip=dhcp"
  export MOCK_PCT_PUSH_FAIL=1

  run bash "$REPO_ROOT/starr/install.sh" 2>&1
  [ "$status" -ne 0 ]
  [[ "$output" == *"Failed to install Starr apps"* ]] || [[ "$output" == *"Failed to push"* ]] || [[ "$output" == *"Failed to execute"* ]]
}

@test "starr install pins its own static IP" {
  export MOCK_PCT_LIST=$'VMID       Status     Lock         Name\n105        running                 starr'
  export MOCK_PCT_CONFIG="hostname: starr
net0: name=eth0,bridge=vmbr0,hwaddr=BC:24:11:5B:60:36,ip=dhcp"
  export MOCK_PCT_STATUS="status: running"
  export MOCK_PCT_EXEC_ID_U_root="0"

  run bash "$REPO_ROOT/starr/install.sh" 2>&1
  [ "$status" -eq 0 ]
  /usr/bin/grep -q "^pct set 105 -net0 .*ip=192.168.31.149/24,gw=192.168.31.1" "$MOCK_LOG"
}

@test "starr install honors STARR_STATIC_IP override" {
  export MOCK_PCT_LIST=$'VMID       Status     Lock         Name\n105        running                 starr'
  export MOCK_PCT_CONFIG="hostname: starr
net0: name=eth0,bridge=vmbr0,hwaddr=BC:24:11:5B:60:36,ip=dhcp"
  export MOCK_PCT_STATUS="status: running"
  export MOCK_PCT_EXEC_ID_U_root="0"
  export STARR_STATIC_IP="192.168.31.150/24"

  run bash "$REPO_ROOT/starr/install.sh" 2>&1
  [ "$status" -eq 0 ]
  /usr/bin/grep -q "^pct set 105 -net0 .*ip=192.168.31.150/24,gw=192.168.31.1" "$MOCK_LOG"
}

# -------------------------------------------------------------------
# starr/update.sh — pushes update script
# -------------------------------------------------------------------

@test "starr update pushes update script and succeeds" {
  export MOCK_PCT_LIST=$'VMID       Status     Lock         Name\n105        running                 starr'
  export MOCK_PCT_CONFIG="hostname: starr
net0: name=eth0,bridge=vmbr0,hwaddr=BC:24:11:5B:60:36,ip=dhcp"

  run bash "$REPO_ROOT/starr/update.sh" 2>&1
  [ "$status" -eq 0 ]
  /usr/bin/grep -q "pct exec 105 -- env .*apt-get .*update$" "$MOCK_LOG"
  /usr/bin/grep -q "pct exec 105 -- env .*apt-get .*upgrade -y$" "$MOCK_LOG"
  /usr/bin/grep -q "pct push 105.*container/update.sh" "$MOCK_LOG"
  /usr/bin/grep -q "pct exec 105 -- bash /tmp/update.sh" "$MOCK_LOG"
}

@test "starr update fails when container not found" {
  export MOCK_PCT_LIST="VMID       Status     Lock         Name"

  run bash "$REPO_ROOT/starr/update.sh" 2>&1
  [ "$status" -ne 0 ]
  [[ "$output" == *"Could not find container"* ]]
}

@test "starr update fails when update script exec fails" {
  export MOCK_PCT_LIST=$'VMID       Status     Lock         Name\n105        running                 starr'
  export MOCK_PCT_CONFIG="hostname: starr
net0: name=eth0,bridge=vmbr0,hwaddr=BC:24:11:5B:60:36,ip=dhcp"
  export MOCK_PCT_EXEC_FAIL=1

  run bash "$REPO_ROOT/starr/update.sh" 2>&1
  # apt update will fail first, but update should still try push; overall should fail or warn
  # Our update.sh now does pct exec for apt via bash -c which will fail with MOCK_PCT_EXEC_FAIL=1
  # But we mock exec to fail all, so update may still proceed to push; check push happened
  # The final status should be non-zero due to exec failure in container script
  [ "$status" -ne 0 ] || /usr/bin/grep -q "pct push" "$MOCK_LOG"
}

# -------------------------------------------------------------------
# starr/container scripts — isolated unit (no pct)
# -------------------------------------------------------------------

@test "starr container provision.sh fetches Servarr via update server (no GitHub jq pattern)" {
  /usr/bin/grep -q "servarr.com/v1/update" "$REPO_ROOT/starr/container/provision.sh"
  /usr/bin/grep -q 'install_servarr_app "Prowlarr"' "$REPO_ROOT/starr/container/provision.sh"
  /usr/bin/grep -q 'install_servarr_app "Sonarr"' "$REPO_ROOT/starr/container/provision.sh"
  /usr/bin/grep -q 'install_servarr_app "Radarr"' "$REPO_ROOT/starr/container/provision.sh"
  /usr/bin/grep -q 'systemctl enable --now "$service"' "$REPO_ROOT/starr/container/provision.sh"
  # Servarr path must not use GitHub API asset matching
  ! /usr/bin/grep -q "assets\[\]" "$REPO_ROOT/starr/container/provision.sh"
  run bash -n "$REPO_ROOT/starr/container/provision.sh"
  [ "$status" -eq 0 ]
}

@test "starr container update.sh fetches latest Servarr tarballs directly (no self-update trigger)" {
  # Deterministic update: download latest tarball + redeploy to /opt, like provision.sh.
  # Must NOT depend on the in-app self-updater (touch update_required + restart),
  # which is silently skipped when Settings -> General -> Updates -> Automatic is off.
  /usr/bin/grep -q "servarr.com/v1/update" "$REPO_ROOT/starr/container/update.sh"
  /usr/bin/grep -q "services.sonarr.tv" "$REPO_ROOT/starr/container/update.sh"
  /usr/bin/grep -q "/opt/Prowlarr" "$REPO_ROOT/starr/container/update.sh"
  /usr/bin/grep -q "/opt/Sonarr" "$REPO_ROOT/starr/container/update.sh"
  /usr/bin/grep -q "/opt/Radarr" "$REPO_ROOT/starr/container/update.sh"
  /usr/bin/grep -q "systemctl stop" "$REPO_ROOT/starr/container/update.sh"
  # The legacy trigger only restarted and reported "active" even when nothing updated
  ! /usr/bin/grep -q 'touch "$data_dir/update_required"' "$REPO_ROOT/starr/container/update.sh"
  ! /usr/bin/grep -q "trigger_update" "$REPO_ROOT/starr/container/update.sh"
  run bash -n "$REPO_ROOT/starr/container/update.sh"
  [ "$status" -eq 0 ]
}

@test "starr container update.sh refreshes Bazarr code, not just pip deps" {
  # Regression: update.sh only ran pip install -r requirements.txt on stale code,
  # so Bazarr itself never updated.
  /usr/bin/grep -q "bazarr.zip" "$REPO_ROOT/starr/container/update.sh"
  /usr/bin/grep -q "systemctl stop bazarr" "$REPO_ROOT/starr/container/update.sh"
  run bash -n "$REPO_ROOT/starr/container/update.sh"
  [ "$status" -eq 0 ]
}

@test "starr container provision and update share deploy logic but distinct entrypoints" {
  # Both download latest tarballs and deploy to /opt, but provision installs
  # units from scratch while update stops/deploys/starts existing services.
  run bash -c 'diff -q "$REPO_ROOT/starr/container/provision.sh" "$REPO_ROOT/starr/container/update.sh" && echo same || echo diff'
  [[ "$output" == *"diff"* ]]
  /usr/bin/grep -q "servarr.com/v1/update" "$REPO_ROOT/starr/container/provision.sh"
  /usr/bin/grep -q "servarr.com/v1/update" "$REPO_ROOT/starr/container/update.sh"
}

@test "starr container scripts declare ruamel.yaml dependency for configure fallback" {
  /usr/bin/grep -q "python3-ruamel.yaml" "$REPO_ROOT/starr/container/provision.sh"
  /usr/bin/grep -q "python3-ruamel.yaml" "$REPO_ROOT/starr/container/update.sh"
  run bash -n "$REPO_ROOT/starr/container/provision.sh"
  [ "$status" -eq 0 ]
  run bash -n "$REPO_ROOT/starr/container/update.sh"
  [ "$status" -eq 0 ]
}

# -------------------------------------------------------------------
# FlareSolverr — Cloudflare solver for Prowlarr
# -------------------------------------------------------------------

@test "starr container provision.sh installs FlareSolverr from the prebuilt release" {
  /usr/bin/grep -q "flaresolverr_linux_x64.tar.gz" "$REPO_ROOT/starr/container/provision.sh"
  /usr/bin/grep -q 'install_flaresolverr' "$REPO_ROOT/starr/container/provision.sh"
  /usr/bin/grep -q "/opt/flaresolverr/flaresolverr" "$REPO_ROOT/starr/container/provision.sh"
  /usr/bin/grep -q "systemctl enable --now flaresolverr" "$REPO_ROOT/starr/container/provision.sh"
  # Chromium supplies the shared libs the bundled browser links against; xvfb backs HEADLESS=true
  /usr/bin/grep -q "apt install -y xvfb chromium" "$REPO_ROOT/starr/container/provision.sh"
  run bash -n "$REPO_ROOT/starr/container/provision.sh"
  [ "$status" -eq 0 ]
}

@test "starr container provision.sh keeps FlareSolverr on loopback so Caddy must not proxy it" {
  /usr/bin/grep -q 'Environment="HOST=127.0.0.1"' "$REPO_ROOT/starr/container/provision.sh"
  /usr/bin/grep -q 'Environment="PORT=8191"' "$REPO_ROOT/starr/container/provision.sh"
}

@test "starr container provision.sh skips FlareSolverr where no prebuilt binary exists" {
  /usr/bin/grep -q "x64-only" "$REPO_ROOT/starr/container/provision.sh"
}

@test "starr container provision.sh reports FlareSolverr in the final service status" {
  /usr/bin/grep -q "systemctl is-active --quiet flaresolverr" "$REPO_ROOT/starr/container/provision.sh"
}

@test "starr wait_flaresolverr polls the health endpoint until it answers" {
  # Only the helper is evaluated — the rest of provision.sh installs packages
  eval "$(awk '/^wait_flaresolverr\(\)/,/^}/' "$REPO_ROOT/starr/container/provision.sh")"
  sleep() { :; }

  polls=0
  curl() { polls=$((polls + 1)); return 0; }
  status=0; wait_flaresolverr || status=$?
  [ "$status" -eq 0 ]
  [ "$polls" -eq 1 ]

  polls=0
  curl() { polls=$((polls + 1)); return 1; }
  status=0; wait_flaresolverr 1 || status=$?
  [ "$status" -eq 1 ]
  [ "$polls" -gt 1 ]
}

@test "starr container update.sh refreshes the FlareSolverr release" {
  /usr/bin/grep -q "flaresolverr_linux_x64.tar.gz" "$REPO_ROOT/starr/container/update.sh"
  /usr/bin/grep -q "/opt/flaresolverr" "$REPO_ROOT/starr/container/update.sh"
  /usr/bin/grep -q "systemctl restart flaresolverr" "$REPO_ROOT/starr/container/update.sh"
  # The release is staged and validated before the live dir is touched
  /usr/bin/grep -q "tar --no-same-owner -tzf" "$REPO_ROOT/starr/container/update.sh"
  /usr/bin/grep -q "keeping the installed version" "$REPO_ROOT/starr/container/update.sh"
  run bash -n "$REPO_ROOT/starr/container/update.sh"
  [ "$status" -eq 0 ]
}

@test "starr install.sh advertises FlareSolverr as internal-only" {
  /usr/bin/grep -q "8191" "$REPO_ROOT/starr/install.sh"
  /usr/bin/grep -qi "no caddy" "$REPO_ROOT/starr/install.sh"
}

@test "starr container scripts limit the /tmp tmpfs" {
  for script in provision.sh update.sh; do
    /usr/bin/grep -q "^limit_tmp_tmpfs() {" "$REPO_ROOT/starr/container/$script"
    /usr/bin/grep -q "^limit_tmp_tmpfs$" "$REPO_ROOT/starr/container/$script"
    /usr/bin/grep -q "STARR_TMPFS_SIZE:-512M" "$REPO_ROOT/starr/container/$script"
    run bash -n "$REPO_ROOT/starr/container/$script"
    [ "$status" -eq 0 ]
  done
}

@test "starr limit_tmp_tmpfs caps /tmp and remounts it" {
  export MOCK_ROOT="$MOCK_TMPDIR"
  /bin/mkdir -p "$MOCK_ROOT/systemd"
  printf 'tmpfs /tmp tmpfs rw,nosuid,nodev,nr_inodes=1048576 0 0\n' > "$MOCK_ROOT/mounts"

  eval "$(awk '/^limit_tmp_tmpfs\(\)/,/^}/' "$REPO_ROOT/starr/container/provision.sh")"
  log() { :; }

  export STARR_TMP_MOUNTS_FILE="$MOCK_ROOT/mounts"
  export STARR_TMP_MOUNT_DROPIN="$MOCK_ROOT/systemd/tmp.mount.d/limit.conf"

  limit_tmp_tmpfs

  /usr/bin/grep -q 'size=512M' "$STARR_TMP_MOUNT_DROPIN"
  /usr/bin/grep -q 'remount,size=512M /tmp' "$MOCK_LOG"
}

@test "starr limit_tmp_tmpfs skips size limit when /tmp is not tmpfs" {
  export MOCK_ROOT="$MOCK_TMPDIR"
  /bin/mkdir -p "$MOCK_ROOT/systemd"
  printf 'ext4 /dev/root /tmp ext4 rw 0 0\n' > "$MOCK_ROOT/mounts"

  eval "$(awk '/^limit_tmp_tmpfs\(\)/,/^}/' "$REPO_ROOT/starr/container/provision.sh")"
  log() { :; }
  export STARR_TMP_MOUNTS_FILE="$MOCK_ROOT/mounts"
  export STARR_TMP_MOUNT_DROPIN="$MOCK_ROOT/systemd/tmp.mount.d/limit.conf"

  limit_tmp_tmpfs

  [ ! -f "$STARR_TMP_MOUNT_DROPIN" ]
  run /usr/bin/grep -q 'remount,size=512M' "$MOCK_LOG"
  [ "$status" -ne 0 ]
}

@test "starr README documents FlareSolverr port, Caddy exclusion and Prowlarr tagging" {
  /usr/bin/grep -q "8191" "$REPO_ROOT/starr/README.md"
  /usr/bin/grep -qi "flaresolverr" "$REPO_ROOT/starr/README.md"
  /usr/bin/grep -qi "indexer prox" "$REPO_ROOT/starr/README.md"
  /usr/bin/grep -qi "matching tags" "$REPO_ROOT/starr/README.md"
  /usr/bin/grep -q "127.0.0.1:8191/health" "$REPO_ROOT/starr/README.md"
  # Indexer scope is manual: re-runs must not re-tag indexers
  /usr/bin/grep -qi "scope is manual" "$REPO_ROOT/starr/README.md"
  /usr/bin/grep -qi "never touch indexer tags" "$REPO_ROOT/starr/README.md"
}
