#!/usr/bin/env bats

setup() {
  export MOCK_TMPDIR=$(mktemp -d)
  export MOCK_LOG="$MOCK_TMPDIR/mock.log"
  export PATH="$BATS_TEST_DIRNAME/../helpers/mocks:$PATH"
  export REPO_ROOT="$BATS_TEST_DIRNAME/../.."
  export BASH_ENV="$BATS_TEST_DIRNAME/../helpers/bypass_root.sh"
  # Hermetic HOME — global discovery executes dotfiles/update.sh, which
  # must never touch the real ~/.dotfiles during tests.
  export HOME="$MOCK_TMPDIR/home"
  /bin/mkdir -p "$HOME"
}

teardown() {
  rm -rf "$MOCK_TMPDIR"
}

# -------------------------------------------------------------------
# update.sh — discovers update scripts
# -------------------------------------------------------------------

@test "update.sh handles specific package argument" {
  mkdir -p "$MOCK_TMPDIR/fakepkg"
  printf '#!/bin/bash\necho "fake update ran"\n' > "$MOCK_TMPDIR/fakepkg/update.sh"
  run bash -c 'cd "$MOCK_TMPDIR" && bash "$REPO_ROOT/update.sh" fakepkg 2>&1'
  [ "$status" -eq 0 ]
  [[ "$output" == *"fake update ran"* ]]
}

@test "update.sh warns for unknown package argument" {
  run bash -c 'cd "$MOCK_TMPDIR" && bash "$REPO_ROOT/update.sh" fakepkg 2>&1'
  [ "$status" -eq 0 ]
  [[ "$output" == *"No update script found for package 'fakepkg'"* ]]
}

@test "update.sh discovers only top-level package update scripts" {
  mkdir -p "$MOCK_TMPDIR/alpha" "$MOCK_TMPDIR/nested/deep"
  printf '#!/bin/bash\necho "alpha update ran"\n' > "$MOCK_TMPDIR/alpha/update.sh"
  printf '#!/bin/bash\necho "nested update ran"\n' > "$MOCK_TMPDIR/nested/deep/update.sh"

  run bash -c 'cd "$MOCK_TMPDIR" && bash "$REPO_ROOT/update.sh" 2>&1'
  [ "$status" -eq 0 ]
  [[ "$output" == *"alpha update ran"* ]]
  [[ "$output" != *"nested update ran"* ]]
  [[ "$output" != *"Executing update for: deep"* ]]
}

@test "update.sh continues after a package failure but exits non-zero with summary" {
  mkdir -p "$MOCK_TMPDIR/failing" "$MOCK_TMPDIR/healthy"
  printf '#!/bin/bash\necho "failing update ran"\nexit 1\n' > "$MOCK_TMPDIR/failing/update.sh"
  printf '#!/bin/bash\necho "healthy update ran"\n' > "$MOCK_TMPDIR/healthy/update.sh"

  run bash -c 'cd "$MOCK_TMPDIR" && bash "$REPO_ROOT/update.sh" 2>&1'
  [ "$status" -ne 0 ]
  [[ "$output" == *"healthy update ran"* ]]
  [[ "$output" == *"Update failed for failing"* ]]
  [[ "$output" == *"Failed updates: failing"* ]]
}
