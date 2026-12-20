#!/usr/bin/env bats

setup() {
  export MOCK_TMPDIR=$(mktemp -d)
  export MOCK_LOG="$MOCK_TMPDIR/mock.log"
  export PATH="$BATS_TEST_DIRNAME/../helpers/mocks:$PATH"
  export REPO_ROOT="$BATS_TEST_DIRNAME/../.."
  export BASH_ENV="$BATS_TEST_DIRNAME/../helpers/bypass_root.sh"
}

teardown() {
  rm -rf "$MOCK_TMPDIR"
}

@test "casa-os update downloads the upstream script before executing it" {
  run /usr/bin/grep -Eq "curl[^|]*\\|[[:space:]]*bash" "$REPO_ROOT/casa-os/update.sh"
  [ "$status" -ne 0 ]
  /usr/bin/grep -q 'tmp=$(mktemp)' "$REPO_ROOT/casa-os/update.sh"
  /usr/bin/grep -q 'curl -fsSL https://get.casaos.io/update -o "$tmp"' "$REPO_ROOT/casa-os/update.sh"
  /usr/bin/grep -q 'bash "$tmp"' "$REPO_ROOT/casa-os/update.sh"
}

@test "casa-os update fails when upstream update download fails" {
  export MOCK_PCT_LIST=$'VMID       Status     Lock         Name\n102        running                 casaos'
  export MOCK_PCT_CONFIG="hostname: casaos"
  export MOCK_PCT_EXEC_FAIL_MATCH="get.casaos.io/update"

  run bash "$REPO_ROOT/casa-os/update.sh" 2>&1
  [ "$status" -ne 0 ]
  [[ "$output" != *"CasaOS update and synchronization process complete"* ]]
  unset MOCK_PCT_EXEC_FAIL_MATCH
}

@test "pulse update downloads the community script before executing it" {
  run /usr/bin/grep -Eq "curl[^|]*\\|[[:space:]]*bash" "$REPO_ROOT/pulse/update.sh"
  [ "$status" -ne 0 ]
  /usr/bin/grep -q 'tmp=$(mktemp)' "$REPO_ROOT/pulse/update.sh"
  /usr/bin/grep -q 'curl -fsSL .* -o "$tmp"' "$REPO_ROOT/pulse/update.sh"
  /usr/bin/grep -q 'bash "$tmp"' "$REPO_ROOT/pulse/update.sh"
}

@test "pulse update fails when downloading the community script fails" {
  export MOCK_PCT_LIST=$'VMID       Status     Lock         Name\n107        running                 pulse'
  export MOCK_PCT_EXEC_FAIL_MATCH="ct/pulse.sh"

  run bash "$REPO_ROOT/pulse/update.sh" 2>&1
  [ "$status" -ne 0 ]
  [[ "$output" != *"Pulse update process complete"* ]]
  unset MOCK_PCT_EXEC_FAIL_MATCH
}
