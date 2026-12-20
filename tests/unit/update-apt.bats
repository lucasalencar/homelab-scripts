#!/usr/bin/env bats

setup() {
  export MOCK_TMPDIR=$(mktemp -d)
  export MOCK_LOG="$MOCK_TMPDIR/mock.log"
  export PATH="$BATS_TEST_DIRNAME/../helpers/mocks:$PATH"
  export REPO_ROOT="$BATS_TEST_DIRNAME/../.."
}

teardown() {
  rm -rf "$MOCK_TMPDIR"
}

@test "container_apt runs apt-get noninteractively with conffile preservation" {
  run bash -c 'source "$REPO_ROOT/common/functions.sh"; container_apt 101 update'
  [ "$status" -eq 0 ]
  /usr/bin/grep -q "^pct exec 101 -- env DEBIAN_FRONTEND=noninteractive LC_ALL=C UCF_FORCE_CONFFOLD=1 APT_LISTCHANGES_FRONTEND=none apt-get -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold update$" "$MOCK_LOG"
}

@test "container_apt fails when the container command fails" {
  export MOCK_PCT_EXEC_FAIL=1
  run bash -c 'source "$REPO_ROOT/common/functions.sh"; container_apt 101 upgrade -y'
  [ "$status" -ne 0 ]
  unset MOCK_PCT_EXEC_FAIL
}

@test "container_apt rejects missing arguments" {
  run bash -c 'source "$REPO_ROOT/common/functions.sh"; container_apt "" update'
  [ "$status" -ne 0 ]
  run bash -c 'source "$REPO_ROOT/common/functions.sh"; container_apt 101'
  [ "$status" -ne 0 ]
}

@test "apt_get_noninteractive passes dpkg conffile options to apt-get" {
  run bash -c 'source "$REPO_ROOT/common/functions.sh"; apt_get_noninteractive dist-upgrade -y'
  [ "$status" -eq 0 ]
  /usr/bin/grep -q "^apt-get -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold dist-upgrade -y$" "$MOCK_LOG"
}

@test "all container update scripts use the noninteractive apt helper" {
  for script in adguard-home caddy casa-os jellyfin nextcloud pulse qbittorrent starr tailscale; do
    /usr/bin/grep -q 'container_apt' "$REPO_ROOT/$script/update.sh"
    run /usr/bin/grep -Eq 'pct exec.*apt (update|upgrade|install)' "$REPO_ROOT/$script/update.sh"
    [ "$status" -ne 0 ]
  done
}

@test "host and VM update scripts harden apt against prompts and locales" {
  for script in proxmox/update.sh nvidia/update.sh; do
    /usr/bin/grep -q 'apt_get_noninteractive' "$REPO_ROOT/$script"
  done
  /usr/bin/grep -q 'DEBIAN_FRONTEND=noninteractive' "$REPO_ROOT/coding-vm/update.sh"
  /usr/bin/grep -q 'LC_ALL=C' "$REPO_ROOT/coding-vm/update.sh"
  /usr/bin/grep -q 'UCF_FORCE_CONFFOLD=1' "$REPO_ROOT/coding-vm/update.sh"
  /usr/bin/grep -q 'APT_LISTCHANGES_FRONTEND=none' "$REPO_ROOT/coding-vm/update.sh"
}
