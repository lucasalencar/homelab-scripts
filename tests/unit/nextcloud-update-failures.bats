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

@test "nextcloud update fails when in-container update fails" {
  export MOCK_PCT_LIST=$'VMID       Status     Lock         Name\n101        running                 nextcloud'
  export MOCK_PCT_CONFIG="hostname: nextcloud"
  export MOCK_PCT_EXEC_FAIL_MATCH="ncp-update"

  run bash "$REPO_ROOT/nextcloud/update.sh" 2>&1
  [ "$status" -ne 0 ]
  [[ "$output" != *"Nextcloud update process complete"* ]]
  unset MOCK_PCT_EXEC_FAIL_MATCH
}

@test "nextcloud update does not mask in-container failures" {
  run /usr/bin/grep -q "Automatic update not available" "$REPO_ROOT/nextcloud/update.sh"
  [ "$status" -ne 0 ]
  /usr/bin/grep -q "falling back to occ upgrade" "$REPO_ROOT/nextcloud/update.sh"
  /usr/bin/grep -q "sudo -u www-data php /var/www/nextcloud/occ upgrade" "$REPO_ROOT/nextcloud/update.sh"
}
