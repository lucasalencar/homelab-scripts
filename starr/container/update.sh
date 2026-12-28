#!/bin/bash
# shellcheck disable=SC2015  # A && log || log is intentional: log is echo and cannot fail
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C
export UCF_FORCE_CONFFOLD=1
export APT_LISTCHANGES_FRONTEND=none

log() { echo "[starr-update] $*"; }

# Dependencies of starr/container/configure.py (migrates CTs provisioned before ruamel)
log "Ensuring configure dependencies..."
apt-get \
    -o Dpkg::Options::="--force-confdef" \
    -o Dpkg::Options::="--force-confold" \
    install -y python3-ruamel.yaml

ARCH=$(dpkg --print-architecture 2>/dev/null || uname -m)
case "$ARCH" in
    amd64|x86_64) SERVARR_ARCH="x64" ;;
    arm64|aarch64) SERVARR_ARCH="arm64" ;;
    armhf|armv7l|armv6l|arm) SERVARR_ARCH="arm" ;;
    *) log "ERROR: unsupported arch $ARCH"; exit 1 ;;
esac
log "Detected arch: $ARCH -> Servarr arch: $SERVARR_ARCH"

# Same compat shim as provision.sh: old glibc cannot load the bundled SQLite
ensure_sqlite_compat() {
    local target="$1"
    local glibc_version glibc_major glibc_minor
    glibc_version=$(ldd --version 2>/dev/null | awk '/ldd/{print $NF}' | head -1 || true)
    glibc_major=$(echo "$glibc_version" | cut -d. -f1)
    glibc_minor=$(echo "$glibc_version" | cut -d. -f2)
    if [ -n "$glibc_major" ] && { [ "$glibc_major" -lt 2 ] || { [ "$glibc_major" -eq 2 ] && [ "${glibc_minor:-0}" -lt 38 ]; }; }; then
        log "  glibc $glibc_version < 2.38, linking system SQLite..."
        mv "$target/libe_sqlite3.so" "$target/libe_sqlite3.so.backup" 2>/dev/null || true
        local system_sqlite="/usr/lib/x86_64-linux-gnu/libsqlite3.so.0"
        case "$ARCH" in
            arm64|aarch64) system_sqlite="/usr/lib/aarch64-linux-gnu/libsqlite3.so.0" ;;
            armhf|armv7l|armv6l|arm) system_sqlite="/usr/lib/arm-linux-gnueabihf/libsqlite3.so.0" ;;
        esac
        if [ -f "$system_sqlite" ]; then
            ln -s "$system_sqlite" "$target/libe_sqlite3.so"
        else
            log "  WARNING: system SQLite not found at $system_sqlite"
        fi
    fi
}

# Caps /tmp tmpfs so a leak cannot exhaust the container memory.
limit_tmp_tmpfs() {
    local tmp_size="${STARR_TMPFS_SIZE:-512M}"
    local mounts_file="${STARR_TMP_MOUNTS_FILE:-/proc/mounts}"
    local mount_dropin="${STARR_TMP_MOUNT_DROPIN:-/etc/systemd/system/tmp.mount.d/limit.conf}"

    if ! [[ "$tmp_size" =~ ^[0-9]+[KMG]?$ ]]; then
        log "  WARNING: invalid STARR_TMPFS_SIZE '$tmp_size' — skipping /tmp tmpfs limit"
        return 0
    fi

    local is_tmpfs=0 _dev _mp _fstype _rest
    while read -r _dev _mp _fstype _rest; do
        if [ "$_mp" = "/tmp" ] && [ "$_fstype" = "tmpfs" ]; then
            is_tmpfs=1
            break
        fi
    done < "$mounts_file"
    if [ "$is_tmpfs" != "1" ]; then
        log "  /tmp is not tmpfs — skipping tmpfs size limit"
        return 0
    fi

    local desired
    desired="[Mount]
Options=mode=1777,strictatime,nosuid,nodev,size=${tmp_size},nr_inodes=1m"
    mkdir -p "$(dirname "$mount_dropin")"
    if [ ! -f "$mount_dropin" ] || [ "$(cat "$mount_dropin" 2>/dev/null || true)" != "$desired" ]; then
        printf '%s\n' "$desired" > "$mount_dropin"
        log "  Limiting /tmp tmpfs to $tmp_size"
    fi
    systemctl daemon-reload
    mount -o "remount,size=${tmp_size}" /tmp 2>/dev/null || log "  WARNING: could not remount /tmp now — limit applies on next boot"
}

# Deploy the latest Servarr tarball over /opt/<app>, preserving the data dir.
# Usage: update_servarr <App> <service> <download_url> <target> <data_dir>
update_servarr() {
    local app="$1" service="$2" dl_url="$3" target="$4" data_dir="$5"

    if [ ! -d "$target" ] && [ ! -d "$data_dir" ]; then
        log "$app not installed — skipping"
        return 0
    fi

    log "Updating $app..."
    log "  URL: $dl_url"

    local tmpdir archive
    tmpdir=$(mktemp -d)
    archive="$tmpdir/archive.tar.gz"
    if ! curl -fsSL -o "$archive" "$dl_url"; then
        log "  download failed — keeping the installed version"
        rm -rf "$tmpdir"
        return 1
    fi

    local extract="$tmpdir/extract" top entry_count source
    mkdir -p "$extract"
    if ! tar --no-same-owner -xzf "$archive" -C "$extract" 2>/dev/null; then
        if ! tar --no-same-owner -xf "$archive" -C "$extract"; then
            log "  archive extraction failed — keeping the installed version"
            rm -rf "$tmpdir"
            return 1
        fi
    fi
    top=$(find "$extract" -mindepth 1 -maxdepth 1 | head -1 || true)
    entry_count=$(find "$extract" -mindepth 1 -maxdepth 1 | wc -l)
    if [ -d "$top" ] && [ "$entry_count" -eq 1 ]; then
        source="$top"
    else
        source="$extract"
    fi
    if [ ! -f "$source/$app" ]; then
        log "  archive missing $app binary — keeping the installed version"
        rm -rf "$tmpdir"
        return 1
    fi

    local backup="${target}.previous"
    systemctl stop "$service" 2>/dev/null || true
    rm -rf "$backup"
    if [ -d "$target" ]; then
        mv "$target" "$backup"
    fi
    mkdir -p "$target"
    if ! cp -a "$source"/. "$target"/; then
        rm -rf "$target"
        if [ -d "$backup" ]; then
            mv "$backup" "$target"
        fi
        systemctl restart "$service" 2>/dev/null || true
        log "  deploy failed — restored the installed version"
        rm -rf "$tmpdir"
        return 1
    fi
    rm -rf "$backup"
    chmod 775 "$target"
    rm -rf "$tmpdir"

    ensure_sqlite_compat "$target"

    mkdir -p "$data_dir"
    chmod 775 "$data_dir" "$target"
    # Tarball is already latest — drop any stale self-update marker
    rm -f "$data_dir/update_required"

    if ! systemctl restart "$service" 2>/dev/null; then
        systemctl start "$service"
    fi
    if systemctl is-active --quiet "$service"; then
        log "  $service: active"
    else
        log "  $service: not active after restart"
        return 1
    fi
}

failed=0

update_servarr "Prowlarr" "prowlarr" "https://prowlarr.servarr.com/v1/update/master/updatefile?os=linux&runtime=netcore&arch=${SERVARR_ARCH}" "/opt/Prowlarr" "/var/lib/prowlarr" || failed=1
update_servarr "Sonarr" "sonarr" "https://services.sonarr.tv/v1/download/main/latest?version=4&os=linux&arch=${SERVARR_ARCH}" "/opt/Sonarr" "/var/lib/sonarr" || failed=1
update_servarr "Radarr" "radarr" "https://radarr.servarr.com/v1/update/master/updatefile?os=linux&runtime=netcore&arch=${SERVARR_ARCH}" "/opt/Radarr" "/var/lib/radarr" || failed=1

# Bazarr ships no self-updater: fetch the latest zip, redeploy the code,
# then refresh the venv against the new requirements.
if [ -d /opt/bazarr ] || [ -d /var/lib/bazarr ]; then
    log "Updating bazarr..."
    log "  URL: https://github.com/morpheus65535/bazarr/releases/latest/download/bazarr.zip"
    baz_tmpdir=$(mktemp -d)
    baz_archive="$baz_tmpdir/bazarr.zip"
    if ! curl -fsSL -o "$baz_archive" "https://github.com/morpheus65535/bazarr/releases/latest/download/bazarr.zip"; then
        log "  download failed — keeping the installed version"
        failed=1
    else
        mkdir -p "$baz_tmpdir/bazextract"
        if ! unzip -q -o "$baz_archive" -d "$baz_tmpdir/bazextract"; then
            log "  archive extraction failed — keeping the installed version"
            failed=1
        else
            baz_entries=$(find "$baz_tmpdir/bazextract" -mindepth 1 -maxdepth 1 | wc -l)
            baz_top=$(find "$baz_tmpdir/bazextract" -mindepth 1 -maxdepth 1 | head -1 || true)
            if [ "$baz_entries" -eq 1 ] && [ -d "$baz_top" ]; then
                baz_source="$baz_top"
            else
                baz_source="$baz_tmpdir/bazextract"
            fi
            if [ ! -f "$baz_source/bazarr.py" ]; then
                log "  archive missing bazarr.py — keeping the installed version"
                failed=1
            else
                systemctl stop bazarr 2>/dev/null || true
                # Clear code but keep the venv dir; stale pyc/source is rebuilt below
                if [ -d /opt/bazarr ]; then
                    find /opt/bazarr -mindepth 1 -maxdepth 1 ! -name venv -exec rm -rf {} + 2>/dev/null || true
                fi
                mkdir -p /opt/bazarr
                cp -a "$baz_source"/. /opt/bazarr/
                chmod 775 /opt/bazarr
                mkdir -p /var/lib/bazarr
                chmod 775 /opt/bazarr /var/lib/bazarr
                sed -i.bak "s/--only-binary=Pillow//g" /opt/bazarr/requirements.txt 2>/dev/null || true
                if [ ! -d /opt/bazarr/venv ]; then
                    python3 -m venv /opt/bazarr/venv
                fi
                /opt/bazarr/venv/bin/pip install --upgrade pip -q
                /opt/bazarr/venv/bin/pip install -r /opt/bazarr/requirements.txt -q
                /opt/bazarr/venv/bin/pip install psycopg2-binary -q 2>/dev/null || true
                if grep -q "ExecStart=/usr/bin/python3" /etc/systemd/system/bazarr.service 2>/dev/null; then
                    sed -i "s|ExecStart=/usr/bin/python3 /opt/bazarr/bazarr.py|ExecStart=/opt/bazarr/venv/bin/python3 /opt/bazarr/bazarr.py|g" /etc/systemd/system/bazarr.service
                    systemctl daemon-reload
                fi
                if ! systemctl restart bazarr 2>/dev/null; then
                    systemctl start bazarr
                fi
                if systemctl is-active --quiet bazarr; then
                    log "  bazarr: active"
                else
                    log "  bazarr: not active after restart"
                    failed=1
                fi
            fi
        fi
    fi
    rm -rf "$baz_tmpdir"
else
    log "bazarr not installed — skipping"
fi

limit_tmp_tmpfs

# FlareSolverr has no self-update: stage the latest prebuilt release, validate it,
# then swap it into place so a failed download never empties /opt
if [ -f /etc/systemd/system/flaresolverr.service ]; then
    log "Refreshing FlareSolverr..."
    fs_tmpdir=$(mktemp -d)
    fs_stage="$fs_tmpdir/stage"
    mkdir -p "$fs_stage"
    refreshed=0
    if curl -fsSL -o "$fs_tmpdir/flaresolverr.tar.gz" \
        "https://github.com/FlareSolverr/FlareSolverr/releases/latest/download/flaresolverr_linux_x64.tar.gz" \
        && tar --no-same-owner -tzf "$fs_tmpdir/flaresolverr.tar.gz" >/dev/null \
        && tar --no-same-owner -xzf "$fs_tmpdir/flaresolverr.tar.gz" -C "$fs_stage" --strip-components=1 \
        && [ -x "$fs_stage/flaresolverr" ]; then
        systemctl stop flaresolverr 2>/dev/null || true
        find /opt/flaresolverr -mindepth 1 -delete 2>/dev/null || rm -rf /opt/flaresolverr/* 2>/dev/null || true
        mkdir -p /opt/flaresolverr
        cp -r "$fs_stage"/. /opt/flaresolverr/
        chmod 755 /opt/flaresolverr/flaresolverr
        if ! systemctl restart flaresolverr 2>/dev/null; then
            systemctl start flaresolverr
        fi
        refreshed=1
    else
        log "  failed to fetch a valid FlareSolverr release — keeping the installed version"
        failed=1
    fi
    rm -rf "$fs_tmpdir"
    if systemctl is-active --quiet flaresolverr; then
        log "  flaresolverr: active"
    elif [ "$refreshed" -eq 1 ]; then
        log "  flaresolverr: not active after restart"
        failed=1
    else
        log "  flaresolverr: untouched (still on the previous version)"
    fi
else
    log "flaresolverr not installed — skipping"
fi

# Seerr: rebuild only when the checkout actually advances; the service
# stays up otherwise (config dir is preserved across rebuilds)
if [ -d /opt/seerr ] || [ -f /etc/systemd/system/seerr.service ]; then
    log "Refreshing seerr..."
    if [ ! -d /opt/seerr/.git ]; then
        log "  /opt/seerr has no git checkout — keeping the installed version"
    else
        pull_output=$(git -C /opt/seerr pull --ff-only 2>&1) && pull_ok=1 || pull_ok=0
        if [ "$pull_ok" -eq 0 ]; then
            log "  git pull failed — keeping the installed version"
            pull_head=$(printf '%s\n' "$pull_output" | head -n 3 || true)
            while IFS= read -r line; do
                log "  $line"
            done <<< "$pull_head"
            failed=1
        elif echo "$pull_output" | grep -qi "already up to date"; then
            log "  seerr already current — no restart needed"
        else
            systemctl stop seerr 2>/dev/null || true
            seerr_refreshed=0
            (
                cd /opt/seerr
                export CYPRESS_INSTALL_BINARY=0
                pnpm install --frozen-lockfile
                export NODE_OPTIONS="--max-old-space-size=3072"
                pnpm build
            ) && seerr_refreshed=1 || seerr_refreshed=0
            if [ "$seerr_refreshed" -eq 1 ]; then
                log "  seerr rebuilt from latest source"
            else
                log "  seerr rebuild failed — restarting previous install"
                failed=1
            fi
            if ! systemctl restart seerr 2>/dev/null; then
                systemctl start seerr 2>/dev/null || true
            fi
        fi
    fi
    if systemctl is-active --quiet seerr; then
        log "  seerr: active"
    else
        log "  seerr: not active after refresh"
        failed=1
    fi
else
    log "seerr not installed — skipping"
fi

log "Update check complete. Service status:"
systemctl is-active --quiet prowlarr && log "  prowlarr: active" || log "  prowlarr: inactive"
systemctl is-active --quiet sonarr && log "  sonarr: active" || log "  sonarr: inactive"
systemctl is-active --quiet radarr && log "  radarr: active" || log "  radarr: inactive"
systemctl is-active --quiet bazarr && log "  bazarr: active" || log "  bazarr: inactive"
systemctl is-active --quiet flaresolverr && log "  flaresolverr: active" || log "  flaresolverr: inactive"
systemctl is-active --quiet seerr && log "  seerr: active" || log "  seerr: inactive"

exit "$failed"
