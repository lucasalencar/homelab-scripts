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

@test "starr container update.sh marks FlareSolverr failures" {
  /usr/bin/grep -A2 "failed to fetch a valid FlareSolverr release" "$REPO_ROOT/starr/container/update.sh" | /usr/bin/grep -q "failed=1"
  /usr/bin/grep -A2 "flaresolverr: not active after restart" "$REPO_ROOT/starr/container/update.sh" | /usr/bin/grep -q "failed=1"
}

@test "starr container update.sh extracts before stopping services" {
  servarr_extract=$(/usr/bin/grep -n "tar --no-same-owner -xzf" "$REPO_ROOT/starr/container/update.sh" | /usr/bin/head -1 | /usr/bin/cut -d: -f1)
  servarr_stop=$(/usr/bin/grep -n 'systemctl stop "\$service"' "$REPO_ROOT/starr/container/update.sh" | /usr/bin/head -1 | /usr/bin/cut -d: -f1)
  [ -n "$servarr_extract" ] && [ -n "$servarr_stop" ] && [ "$servarr_extract" -lt "$servarr_stop" ]

  bazarr_extract=$(/usr/bin/grep -n "unzip -q" "$REPO_ROOT/starr/container/update.sh" | /usr/bin/head -1 | /usr/bin/cut -d: -f1)
  bazarr_stop=$(/usr/bin/grep -n "systemctl stop bazarr" "$REPO_ROOT/starr/container/update.sh" | /usr/bin/head -1 | /usr/bin/cut -d: -f1)
  [ -n "$bazarr_extract" ] && [ -n "$bazarr_stop" ] && [ "$bazarr_extract" -lt "$bazarr_stop" ]
  /usr/bin/grep -q "bazarr.py" "$REPO_ROOT/starr/container/update.sh"
}

@test "starr container update.sh is strict and noninteractive" {
  /usr/bin/grep -q "set -euo pipefail" "$REPO_ROOT/starr/container/update.sh"
  /usr/bin/grep -q "DEBIAN_FRONTEND=noninteractive" "$REPO_ROOT/starr/container/update.sh"
  /usr/bin/grep -q "LC_ALL=C" "$REPO_ROOT/starr/container/update.sh"
  /usr/bin/grep -q "UCF_FORCE_CONFFOLD=1" "$REPO_ROOT/starr/container/update.sh"
  /usr/bin/grep -q "python3-ruamel.yaml" "$REPO_ROOT/starr/container/update.sh"
  run bash -n "$REPO_ROOT/starr/container/update.sh"
  [ "$status" -eq 0 ]
}
