#!/usr/bin/env bats

setup() {
  export MOCK_TMPDIR=$(mktemp -d)
  export MOCK_LOG="$MOCK_TMPDIR/mock.log"
  export PATH="$BATS_TEST_DIRNAME/../helpers/mocks:$PATH"
  export REPO_ROOT="$BATS_TEST_DIRNAME/../.."
  export BASH_ENV="$BATS_TEST_DIRNAME/../helpers/bypass_root.sh"
  # Hermetic user registry — scripts under test resolve .server_users here,
  # never the real repo file.
  export SERVER_USERS_FILE="$MOCK_TMPDIR/.server_users"
  for mock in ssh scp systemctl kvm-ok grdctl apt-get chown openssl; do
    chmod +x "$BATS_TEST_DIRNAME/../helpers/mocks/$mock"
  done
  echo "testuser" > "$SERVER_USERS_FILE"
  echo "ssh-ed25519 AAAAC3Nzc2VudGVzdA== bats-test" > "$MOCK_TMPDIR/testkey.pub"
}

teardown() {
  rm -rf "$MOCK_TMPDIR"
}

_install_env() {
  export CODING_VM_NESTED_STATUS="Y"
  export CODING_VM_IMAGE_DIR="$MOCK_TMPDIR/images"
  export CODING_VM_SKIP_DOWNLOAD="1"
  export CODING_VM_SKIP_CHECKSUM="1"
  export CODING_VM_WAIT_TIMEOUT="1"
  export CODING_VM_SSH_PUBKEY_FILE="$MOCK_TMPDIR/testkey.pub"
  export CODING_VM_PROVISION_KEY_FILE="$MOCK_TMPDIR/provision-key"
  export CODING_VM_MIN_IMAGE_BYTES="0"
  export MOCK_PVESH_STORAGE='[{"storage":"local","type":"dir","content":"import,backup,iso,vztmpl,snippets","path":"'"$MOCK_TMPDIR"'/vz"},{"storage":"local-lvm","type":"lvmthin","content":"images,rootdir"}]'
}

# -------------------------------------------------------------------
# coding-vm/install.sh
# -------------------------------------------------------------------

@test "coding-vm install aborts when nested virtualization is disabled" {
  _install_env
  export CODING_VM_NESTED_STATUS="N"
  run bash "$REPO_ROOT/coding-vm/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"ested"* ]] || [[ "$output" == *"KVM"* ]]
}

@test "coding-vm install is idempotent when VM already exists" {
  _install_env
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n201  code                   running    8192              80.00 12345'
  run bash "$REPO_ROOT/coding-vm/install.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"already exists"* ]]
  ! grep -q "^qm create" "$MOCK_LOG"
}

@test "coding-vm install creates VM when absent" {
  _install_env
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n200  home-assistant       running    4096              32.00 12345'
  run bash "$REPO_ROOT/coding-vm/install.sh"
  [ "$status" -eq 0 ]
  grep -q "^qm create" "$MOCK_LOG"
  grep -q "^qm importdisk" "$MOCK_LOG"
  grep -q "^qm set" "$MOCK_LOG"
  grep -q "^qm resize" "$MOCK_LOG"
  grep -q "^qm start" "$MOCK_LOG"
  grep -q "^scp " "$MOCK_LOG"
  grep -q "^ssh " "$MOCK_LOG"
  grep -q "cpu.*host" "$MOCK_LOG"
  grep -q "discard=on,ssd=1" "$MOCK_LOG"
}

@test "coding-vm install defaults to onboot 1 for autostart" {
  _install_env
  unset CODING_VM_ONBOOT
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n200  home-assistant       running    4096              32.00 12345'
  run bash "$REPO_ROOT/coding-vm/install.sh"
  [ "$status" -eq 0 ]
  grep -q -- "--onboot 1" "$MOCK_LOG"
}

@test "coding-vm install respects onboot override" {
  _install_env
  export CODING_VM_ONBOOT="0"
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n200  home-assistant       running    4096              32.00 12345'
  run bash "$REPO_ROOT/coding-vm/install.sh"
  [ "$status" -eq 0 ]
  grep -q -- "--onboot 0" "$MOCK_LOG"
}

@test "coding-vm install defaults to 16GB memory with balloon disabled" {
  _install_env
  unset CODING_VM_MEMORY_MB
  unset CODING_VM_BALLOON_MB
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n200  home-assistant       running    4096              32.00 12345'
  run bash "$REPO_ROOT/coding-vm/install.sh"
  [ "$status" -eq 0 ]
  grep -q -- "--memory 16384" "$MOCK_LOG"
  grep -q -- "--balloon 16384" "$MOCK_LOG"
}

@test "coding-vm install respects memory/balloon overrides" {
  _install_env
  export CODING_VM_MEMORY_MB="16384"
  export CODING_VM_BALLOON_MB="8192"
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n200  home-assistant       running    4096              32.00 12345'
  run bash "$REPO_ROOT/coding-vm/install.sh"
  [ "$status" -eq 0 ]
  grep -q -- "--memory 16384" "$MOCK_LOG"
  grep -q -- "--balloon 8192" "$MOCK_LOG"
}

@test "coding-vm install verifies image against Ubuntu SHA256SUMS star-marker format" {
  _install_env
  export CODING_VM_SKIP_DOWNLOAD="0"
  export CODING_VM_SKIP_CHECKSUM="0"
  export CODING_VM_MIN_IMAGE_BYTES="0"
  export CODING_VM_IMAGE_URL="https://example.invalid/noble-server-cloudimg-amd64.img"
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n200  home-assistant       running    4096              32.00 12345'
  mkdir -p "$CODING_VM_IMAGE_DIR"
  printf 'fake-image-bytes' > "$CODING_VM_IMAGE_DIR/noble-server-cloudimg-amd64.img"
  export MOCK_SHA256SUMS_LINE="$(sha256sum "$CODING_VM_IMAGE_DIR/noble-server-cloudimg-amd64.img" | awk '{print $1}') *noble-server-cloudimg-amd64.img"
  mkdir -p "$MOCK_TMPDIR/bin"
  cat > "$MOCK_TMPDIR/bin/curl" <<'EOF'
#!/usr/bin/env bash
echo "curl $*" >> "$MOCK_LOG"
outfile=""
args=("$@")
for ((i=0; i<${#args[@]}; i++)); do
  if [ "${args[i]}" = "-o" ]; then
    outfile="${args[i+1]}"
  fi
done
url="${args[${#args[@]}-1]}"
if [[ "$url" == */SHA256SUMS ]]; then
  echo "$MOCK_SHA256SUMS_LINE" > "$outfile"
fi
exit 0
EOF
  # NOTE: chmod is shadowed by a no-op logging mock under test PATH —
  # newly created fixtures need the real binary to become executable.
  /bin/chmod +x "$MOCK_TMPDIR/bin/curl"
  export PATH="$MOCK_TMPDIR/bin:$PATH"
  run bash "$REPO_ROOT/coding-vm/install.sh"
  [ "$status" -eq 0 ]
  grep -q "^qm create" "$MOCK_LOG"
}

@test "coding-vm install sets vendor snippet for first-boot agent" {
  _install_env
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n200  home-assistant       running    4096              32.00 12345'
  run bash "$REPO_ROOT/coding-vm/install.sh"
  [ "$status" -eq 0 ]
  grep -q "cicustom" "$MOCK_LOG"
  grep -q "vendor=" "$MOCK_LOG"
  [ -f "$MOCK_TMPDIR/vz/snippets/coding-vm-vendor.yaml" ]
  grep -q "qemu-guest-agent" "$MOCK_TMPDIR/vz/snippets/coding-vm-vendor.yaml"
}

@test "coding-vm install enables snippets on local when missing" {
  _install_env
  export MOCK_PVESH_STORAGE='[{"storage":"local","type":"dir","content":"import,backup,iso,vztmpl","path":"'"$MOCK_TMPDIR"'/vz"}]'
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n200  home-assistant       running    4096              32.00 12345'
  run bash "$REPO_ROOT/coding-vm/install.sh"
  [ "$status" -eq 0 ]
  grep -q "pvesm set local" "$MOCK_LOG"
  grep -q "cicustom" "$MOCK_LOG"
}

@test "coding-vm install rejects a truncated image" {
  _install_env
  export CODING_VM_MIN_IMAGE_BYTES="104857600"
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n200  home-assistant       running    4096              32.00 12345'
  run bash "$REPO_ROOT/coding-vm/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"mage"* ]]
  ! grep -q "^qm create" "$MOCK_LOG"
}

@test "coding-vm install uses a dedicated host provisioning key" {
  _install_env
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n200  home-assistant       running    4096              32.00 12345'
  run bash "$REPO_ROOT/coding-vm/install.sh"
  [ "$status" -eq 0 ]
  grep -q "^ssh-keygen" "$MOCK_LOG"
  grep -qF -- "-i $MOCK_TMPDIR/provision-key" "$MOCK_LOG"
  grep -q -- "--sshkeys" "$MOCK_LOG"
}

@test "coding-vm install fails without a user key" {
  _install_env
  unset CODING_VM_SSH_PUBKEY_FILE
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n200  home-assistant       running    4096              32.00 12345'
  run bash "$REPO_ROOT/coding-vm/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"CODING_VM_SSH_PUBKEY_FILE"* ]]
  ! grep -q "^qm create" "$MOCK_LOG"
}

@test "coding-vm install fails clearly when provisioning .pub is missing" {
  _install_env
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n200  home-assistant       running    4096              32.00 12345'
  touch "$CODING_VM_PROVISION_KEY_FILE"
  rm -f "$CODING_VM_PROVISION_KEY_FILE.pub"
  run bash "$REPO_ROOT/coding-vm/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *".pub"* ]]
  ! grep -q "^qm create" "$MOCK_LOG"
}

@test "coding-vm install fails when bridge is missing" {
  _install_env
  export MOCK_IP_LINK_SHOW="1: lo: <LOOPBACK> mtu 65536"
  export CODING_VM_BRIDGE="vmbr9"
  run bash "$REPO_ROOT/coding-vm/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"bridge"* ]]
}

@test "coding-vm install fails when storage has no space" {
  _install_env
  export MOCK_PVESM_STATUS=$'Name             Type     Status           Total            Used       Available        %\nlocal-lvm         lvmthin active        200000000       199999000        1000     99.00%'
  run bash "$REPO_ROOT/coding-vm/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"space"* ]] || [[ "$output" == *"storage"* ]]
}

# -------------------------------------------------------------------
# coding-vm/update.sh
# -------------------------------------------------------------------

@test "coding-vm update fails when VM is missing" {
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID'
  run bash "$REPO_ROOT/coding-vm/update.sh" 2>&1
  [ "$status" -ne 0 ]
  [[ "$output" == *"code"* ]]
}

@test "coding-vm update upgrades via guest agent when running" {
  unset MOCK_QM_GUEST_EXEC_TIMEOUT MOCK_QM_GUEST_EXEC_STATUS MOCK_QM_GUEST_EXEC_OUTPUT
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n201  code                   running    8192              80.00 12345'
  export MOCK_QM_STATUS="status: running"
  run bash "$REPO_ROOT/coding-vm/update.sh" 2>&1
  [ "$status" -eq 0 ]
  grep -q "^qm guest exec" "$MOCK_LOG"
}

@test "coding-vm update waits for the upgrade past the exec timeout" {
  unset MOCK_QM_GUEST_EXEC_OUTPUT
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n201  code                   running    8192              80.00 12345'
  export MOCK_QM_STATUS="status: running"
  export MOCK_QM_GUEST_EXEC_TIMEOUT=1
  export MOCK_QM_GUEST_EXEC_STATUS='{"exited": 1, "exitcode": 0, "out-data": "", "err-data": ""}'
  run bash "$REPO_ROOT/coding-vm/update.sh" 2>&1
  [ "$status" -eq 0 ]
  grep -q "^qm guest exec-status" "$MOCK_LOG"
  unset MOCK_QM_GUEST_EXEC_TIMEOUT MOCK_QM_GUEST_EXEC_STATUS
}

@test "coding-vm update fails when guest apt fails" {
  unset MOCK_QM_GUEST_EXEC_TIMEOUT MOCK_QM_GUEST_EXEC_STATUS MOCK_QM_GUEST_GETENT_FAIL
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n201  code                   running    8192              80.00 12345'
  export MOCK_QM_STATUS="status: running"
  export MOCK_QM_GUEST_EXEC_OUTPUT='{"out-data": "", "err-data": "E: boom", "exitcode": 100, "exited": 1}'
  run bash "$REPO_ROOT/coding-vm/update.sh" 2>&1
  [ "$status" -ne 0 ]
  unset MOCK_QM_GUEST_EXEC_OUTPUT
}

@test "coding-vm update aborts early without guest DNS" {
  unset MOCK_QM_GUEST_EXEC_TIMEOUT MOCK_QM_GUEST_EXEC_STATUS MOCK_QM_GUEST_EXEC_OUTPUT
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n201  code                   running    8192              80.00 12345'
  export MOCK_QM_STATUS="status: running"
  export MOCK_QM_GUEST_GETENT_FAIL=1
  run bash "$REPO_ROOT/coding-vm/update.sh" 2>&1
  [ "$status" -ne 0 ]
  [[ "$output" == *"DNS"* ]]
  run /usr/bin/grep -q "apt-get upgrade" "$MOCK_LOG"
  [ "$status" -ne 0 ]
  unset MOCK_QM_GUEST_GETENT_FAIL
}

@test "coding-vm update hardens guest apt env and conffiles" {
  /usr/bin/grep -q "DEBIAN_FRONTEND=noninteractive" "$REPO_ROOT/coding-vm/update.sh"
  /usr/bin/grep -q "LC_ALL=C" "$REPO_ROOT/coding-vm/update.sh"
  /usr/bin/grep -q "UCF_FORCE_CONFFOLD=1" "$REPO_ROOT/coding-vm/update.sh"
  /usr/bin/grep -q "APT_LISTCHANGES_FRONTEND=none" "$REPO_ROOT/coding-vm/update.sh"
  /usr/bin/grep -q "Dpkg::Options::=--force-confdef" "$REPO_ROOT/coding-vm/update.sh"
  /usr/bin/grep -q "Dpkg::Options::=--force-confold" "$REPO_ROOT/coding-vm/update.sh"
}

# -------------------------------------------------------------------
# coding-vm/provision.sh --check-only (guest-side validations)
# -------------------------------------------------------------------

@test "coding-vm provision check-only passes with KVM device" {
  touch "$MOCK_TMPDIR/kvm"
  export CODING_VM_TEST_MODE="1"
  export CODING_VM_KVM_DEVICE="$MOCK_TMPDIR/kvm"
  run bash "$REPO_ROOT/coding-vm/provision.sh" --check-only
  [ "$status" -eq 0 ]
  grep -q "^kvm-ok" "$MOCK_LOG"
}

# -------------------------------------------------------------------
# coding-vm/ssh-setup.sh (client-side, HOME is faked)
# -------------------------------------------------------------------

@test "coding-vm ssh-setup generates key, copies it and writes ssh config" {
  export HOME="$MOCK_TMPDIR/home"
  mkdir -p "$HOME/.ssh"
  for mock in ssh-keygen ssh-copy-id; do
    chmod +x "$BATS_TEST_DIRNAME/../helpers/mocks/$mock"
  done
  run bash "$REPO_ROOT/coding-vm/ssh-setup.sh" "testuser@10.0.0.10"
  [ "$status" -eq 0 ]
  grep -q "^ssh-keygen" "$MOCK_LOG"
  grep -q "^ssh-copy-id" "$MOCK_LOG"
  grep -q "^Host code$" "$HOME/.ssh/config"
  grep -q "HostName 10.0.0.10" "$HOME/.ssh/config"
}

@test "coding-vm ssh-setup does not regenerate an existing key" {
  export HOME="$MOCK_TMPDIR/home"
  mkdir -p "$HOME/.ssh"
  touch "$HOME/.ssh/code"
  for mock in ssh-keygen ssh-copy-id; do
    chmod +x "$BATS_TEST_DIRNAME/../helpers/mocks/$mock"
  done
  : > "$MOCK_LOG"
  run bash "$REPO_ROOT/coding-vm/ssh-setup.sh" "10.0.0.10"
  [ "$status" -eq 0 ]
  ! grep -q "^ssh-keygen" "$MOCK_LOG"
  grep -q "^ssh-copy-id" "$MOCK_LOG"
}

@test "coding-vm ssh-setup fails without an IP" {
  export HOME="$MOCK_TMPDIR/home"
  mkdir -p "$HOME/.ssh"
  run bash "$REPO_ROOT/coding-vm/ssh-setup.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"IP"* ]]
}

@test "coding-vm ssh-setup updates HostName on re-run with new IP" {
  export HOME="$MOCK_TMPDIR/home"
  mkdir -p "$HOME/.ssh"
  for mock in ssh-keygen ssh-copy-id; do
    chmod +x "$BATS_TEST_DIRNAME/../helpers/mocks/$mock"
  done
  run bash "$REPO_ROOT/coding-vm/ssh-setup.sh" "testuser@10.0.0.10"
  [ "$status" -eq 0 ]
  run bash "$REPO_ROOT/coding-vm/ssh-setup.sh" "testuser@10.0.0.99"
  [ "$status" -eq 0 ]
  grep -q "HostName 10.0.0.99" "$HOME/.ssh/config"
  [ "$(grep -c "^Host code$" "$HOME/.ssh/config")" -eq 1 ]
}

@test "coding-vm provision check-only aborts without KVM device" {
  export CODING_VM_TEST_MODE="1"
  export CODING_VM_KVM_DEVICE="$MOCK_TMPDIR/no-kvm-here"
  run bash "$REPO_ROOT/coding-vm/provision.sh" --check-only
  [ "$status" -ne 0 ]
}

@test "coding-vm provision check-only fails when kvm-ok fails" {
  touch "$MOCK_TMPDIR/kvm"
  export CODING_VM_TEST_MODE="1"
  export CODING_VM_KVM_DEVICE="$MOCK_TMPDIR/kvm"
  export MOCK_KVM_OK_FAIL="1"
  run bash "$REPO_ROOT/coding-vm/provision.sh" --check-only
  [ "$status" -ne 0 ]
}

@test "coding-vm provision check-only fails when ssh inactive" {
  touch "$MOCK_TMPDIR/kvm"
  export CODING_VM_TEST_MODE="1"
  export CODING_VM_KVM_DEVICE="$MOCK_TMPDIR/kvm"
  export MOCK_SYSTEMCTL_FAIL="1"
  run bash "$REPO_ROOT/coding-vm/provision.sh" --check-only
  [ "$status" -ne 0 ]
}

# -------------------------------------------------------------------
# coding-vm/provision.sh system RDP (grdctl --system, headless-safe)
# -------------------------------------------------------------------

# Shadow `ss` with canned listener output (no ss mock ships in
# helpers/mocks). Set MOCK_SS_OUTPUT to the `ss -ltn` lines to report.
_mock_ss() {
  mkdir -p "$MOCK_TMPDIR/bin"
  cat > "$MOCK_TMPDIR/bin/ss" <<'EOF'
#!/usr/bin/env bash
echo "ss $*" >> "$MOCK_LOG"
printf '%s\n' "${MOCK_SS_OUTPUT:-}"
exit 0
EOF
  # NOTE: chmod is shadowed by a no-op logging mock under test PATH —
  # newly created fixtures need the real binary to become executable.
  /bin/chmod +x "$MOCK_TMPDIR/bin/ss"
  export PATH="$MOCK_TMPDIR/bin:$PATH"
}

@test "coding-vm provision skips system RDP without credentials" {
  touch "$MOCK_TMPDIR/kvm"
  export CODING_VM_TEST_MODE="1"
  export CODING_VM_KVM_DEVICE="$MOCK_TMPDIR/kvm"
  export CODING_VM_SKIP_APT="1"
  export CODING_VM_USER="testuser"
  unset CODING_VM_RDP_USER
  unset CODING_VM_RDP_PASSWORD
  export CODING_VM_RDP_ENV_FILE="$MOCK_TMPDIR/no-rdp.env"
  : > "$MOCK_LOG"
  run bash "$REPO_ROOT/coding-vm/provision.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"RDP"* ]]
  ! grep -q "^grdctl " "$MOCK_LOG"
}

@test "coding-vm provision configures system RDP with credentials" {
  touch "$MOCK_TMPDIR/kvm"
  export CODING_VM_TEST_MODE="1"
  export CODING_VM_KVM_DEVICE="$MOCK_TMPDIR/kvm"
  export CODING_VM_SKIP_APT="1"
  export CODING_VM_GUI="1"
  export CODING_VM_USER="testuser"
  export CODING_VM_GUI="1"
  export CODING_VM_RDP_USER="rdpuser"
  export CODING_VM_RDP_PASSWORD="fixture-pass"
  export CODING_VM_RDP_CERT_DIR="$MOCK_TMPDIR/certs"
  export CODING_VM_RDP_ENV_FILE="$MOCK_TMPDIR/no-rdp.env"
  _mock_ss
  export MOCK_SS_OUTPUT="LISTEN 0 4096 0.0.0.0:3389 0.0.0.0:*"
  export CODING_VM_DM_LINK="$MOCK_TMPDIR/display-manager.service"
  touch "$MOCK_TMPDIR/gdm.service"
  export CODING_VM_GDM_FRAGMENT="$MOCK_TMPDIR/gdm.service"
  : > "$MOCK_LOG"
  run bash "$REPO_ROOT/coding-vm/provision.sh"
  [ "$status" -eq 0 ]
  grep -q "^openssl " "$MOCK_LOG"
  grep -q "^grdctl --system rdp set-tls-cert" "$MOCK_LOG"
  grep -q "^grdctl --system rdp set-tls-key" "$MOCK_LOG"
  grep -q "^grdctl --system rdp set-credentials rdpuser" "$MOCK_LOG"
  grep -q "^grdctl --system rdp enable" "$MOCK_LOG"
  grep -q "gnome-remote-desktop" "$MOCK_LOG"
  [ -f "$MOCK_TMPDIR/certs/rdp-tls.crt" ]
  [ -f "$MOCK_TMPDIR/certs/rdp-tls.key" ]
}

@test "coding-vm provision restarts gnome-remote-desktop to apply RDP config" {
  touch "$MOCK_TMPDIR/kvm"
  export CODING_VM_TEST_MODE="1"
  export CODING_VM_KVM_DEVICE="$MOCK_TMPDIR/kvm"
  export CODING_VM_SKIP_APT="1"
  export CODING_VM_GUI="1"
  export CODING_VM_USER="testuser"
  export CODING_VM_RDP_USER="rdpuser"
  export CODING_VM_RDP_PASSWORD="fixture-pass"
  export CODING_VM_RDP_CERT_DIR="$MOCK_TMPDIR/certs6"
  export CODING_VM_RDP_ENV_FILE="$MOCK_TMPDIR/no-rdp.env"
  unset MOCK_SYSTEMCTL_FAIL
  _mock_ss
  export MOCK_SS_OUTPUT="LISTEN 0 4096 0.0.0.0:3389 0.0.0.0:*"
  export CODING_VM_DM_LINK="$MOCK_TMPDIR/dm-rdp.service"
  touch "$MOCK_TMPDIR/gdm.service"
  export CODING_VM_GDM_FRAGMENT="$MOCK_TMPDIR/gdm.service"
  : > "$MOCK_LOG"
  run bash "$REPO_ROOT/coding-vm/provision.sh"
  [ "$status" -eq 0 ]
  grep -q "restart.*gnome-remote-desktop" "$MOCK_LOG"
}

@test "coding-vm provision loads RDP password from env file" {
  touch "$MOCK_TMPDIR/kvm"
  export CODING_VM_TEST_MODE="1"
  export CODING_VM_KVM_DEVICE="$MOCK_TMPDIR/kvm"
  export CODING_VM_SKIP_APT="1"
  export CODING_VM_GUI="1"
  export CODING_VM_USER="testuser"
  export CODING_VM_GUI="1"
  export CODING_VM_RDP_USER="rdpuser"
  unset CODING_VM_RDP_PASSWORD
  export CODING_VM_RDP_CERT_DIR="$MOCK_TMPDIR/certs2"
  export CODING_VM_RDP_ENV_FILE="$MOCK_TMPDIR/rdp.env"
  printf "CODING_VM_RDP_PASSWORD='file-pass'\n" > "$MOCK_TMPDIR/rdp.env"
  _mock_ss
  export MOCK_SS_OUTPUT="LISTEN 0 4096 0.0.0.0:3389 0.0.0.0:*"
  export CODING_VM_DM_LINK="$MOCK_TMPDIR/display-manager.service"
  touch "$MOCK_TMPDIR/gdm.service"
  export CODING_VM_GDM_FRAGMENT="$MOCK_TMPDIR/gdm.service"
  : > "$MOCK_LOG"
  run bash "$REPO_ROOT/coding-vm/provision.sh"
  [ "$status" -eq 0 ]
  grep -q "^grdctl --system rdp set-credentials rdpuser" "$MOCK_LOG"
}

@test "coding-vm provision check-only validates system RDP when configured" {
  touch "$MOCK_TMPDIR/kvm"
  export CODING_VM_TEST_MODE="1"
  export CODING_VM_KVM_DEVICE="$MOCK_TMPDIR/kvm"
  export CODING_VM_RDP_USER="rdpuser"
  export CODING_VM_RDP_PASSWORD="fixture-pass"
  export CODING_VM_RDP_CERT_DIR="$MOCK_TMPDIR/certs3"
  export CODING_VM_RDP_ENV_FILE="$MOCK_TMPDIR/no-rdp.env"
  /bin/mkdir -p "$MOCK_TMPDIR/certs3"
  touch "$MOCK_TMPDIR/certs3/rdp-tls.crt" "$MOCK_TMPDIR/certs3/rdp-tls.key"
  export MOCK_SYSTEMCTL_FAIL="1"
  run bash "$REPO_ROOT/coding-vm/provision.sh" --check-only
  [ "$status" -ne 0 ]
}

@test "coding-vm provision check-only fails when RDP port is not listening" {
  touch "$MOCK_TMPDIR/kvm"
  export CODING_VM_TEST_MODE="1"
  export CODING_VM_KVM_DEVICE="$MOCK_TMPDIR/kvm"
  unset MOCK_SYSTEMCTL_FAIL
  export CODING_VM_GUI="1"
  export CODING_VM_RDP_USER="rdpuser"
  export CODING_VM_RDP_PASSWORD="fixture-pass"
  export CODING_VM_RDP_CERT_DIR="$MOCK_TMPDIR/certs4"
  export CODING_VM_RDP_ENV_FILE="$MOCK_TMPDIR/no-rdp.env"
  /bin/mkdir -p "$MOCK_TMPDIR/certs4"
  touch "$MOCK_TMPDIR/certs4/rdp-tls.crt" "$MOCK_TMPDIR/certs4/rdp-tls.key"
  _mock_ss
  export MOCK_SS_OUTPUT="LISTEN 0 4096 0.0.0.0:22 0.0.0.0:*"
  run bash "$REPO_ROOT/coding-vm/provision.sh" --check-only
  [ "$status" -ne 0 ]
  [[ "$output" == *"3389"* ]]
}

@test "coding-vm provision check-only passes when RDP port is listening" {
  touch "$MOCK_TMPDIR/kvm"
  export CODING_VM_TEST_MODE="1"
  export CODING_VM_KVM_DEVICE="$MOCK_TMPDIR/kvm"
  unset MOCK_SYSTEMCTL_FAIL
  export CODING_VM_GUI="1"
  export CODING_VM_RDP_USER="rdpuser"
  export CODING_VM_RDP_PASSWORD="fixture-pass"
  export CODING_VM_RDP_CERT_DIR="$MOCK_TMPDIR/certs5"
  export CODING_VM_RDP_ENV_FILE="$MOCK_TMPDIR/no-rdp.env"
  /bin/mkdir -p "$MOCK_TMPDIR/certs5"
  touch "$MOCK_TMPDIR/certs5/rdp-tls.crt" "$MOCK_TMPDIR/certs5/rdp-tls.key"
  _mock_ss
  export MOCK_SS_OUTPUT="LISTEN 0 4096 0.0.0.0:3389 0.0.0.0:*"
  run bash "$REPO_ROOT/coding-vm/provision.sh" --check-only
  [ "$status" -eq 0 ]
}

# -------------------------------------------------------------------
# coding-vm/install.sh RDP secret transport (file, never ssh argv)
# -------------------------------------------------------------------

@test "coding-vm install ships RDP password via file without leaking secret" {
  _install_env
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n200  home-assistant       running    4096              32.00 12345'
  export CODING_VM_RDP_USER="rdpuser"
  export CODING_VM_RDP_PASSWORD="s3cret-xyz-123"
  run bash "$REPO_ROOT/coding-vm/install.sh"
  [ "$status" -eq 0 ]
  grep -q "coding-vm-rdp.env" "$MOCK_LOG"
  ! grep -q "s3cret-xyz-123" "$MOCK_LOG"
  grep -q "CODING_VM_RDP_USER=rdpuser" "$MOCK_LOG"
}

@test "coding-vm install skips RDP file transport without password" {
  _install_env
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n200  home-assistant       running    4096              32.00 12345'
  unset CODING_VM_RDP_PASSWORD
  run bash "$REPO_ROOT/coding-vm/install.sh"
  [ "$status" -eq 0 ]
  ! grep -q "coding-vm-rdp.env" "$MOCK_LOG"
}

# -------------------------------------------------------------------
# coding-vm GUI option (CODING_VM_GUI=0 headless, default with GUI)
# -------------------------------------------------------------------

@test "coding-vm provision installs headless packages by default" {
  touch "$MOCK_TMPDIR/kvm"
  export CODING_VM_TEST_MODE="1"
  export CODING_VM_KVM_DEVICE="$MOCK_TMPDIR/kvm"
  export CODING_VM_SKIP_APT="0"
  export CODING_VM_USER="testuser"
  unset CODING_VM_GUI
  unset CODING_VM_RDP_USER
  unset CODING_VM_RDP_PASSWORD
  export CODING_VM_RDP_ENV_FILE="$MOCK_TMPDIR/no-rdp.env"
  : > "$MOCK_LOG"
  run bash "$REPO_ROOT/coding-vm/provision.sh"
  [ "$status" -eq 0 ]
  grep -q "^apt-get install" "$MOCK_LOG"
  grep -q "qemu-guest-agent" "$MOCK_LOG"
  ! grep -q "ubuntu-desktop-minimal" "$MOCK_LOG"
  ! grep -q "^apt-get install.*gnome-remote-desktop" "$MOCK_LOG"
}

@test "coding-vm provision installs desktop packages when GUI enabled" {
  touch "$MOCK_TMPDIR/kvm"
  export CODING_VM_TEST_MODE="1"
  export CODING_VM_KVM_DEVICE="$MOCK_TMPDIR/kvm"
  export CODING_VM_SKIP_APT="0"
  export CODING_VM_USER="testuser"
  export CODING_VM_GUI="1"
  unset CODING_VM_RDP_USER
  unset CODING_VM_RDP_PASSWORD
  export CODING_VM_RDP_ENV_FILE="$MOCK_TMPDIR/no-rdp.env"
  export CODING_VM_DM_LINK="$MOCK_TMPDIR/dm-desktop.service"
  touch "$MOCK_TMPDIR/gdm.service"
  export CODING_VM_GDM_FRAGMENT="$MOCK_TMPDIR/gdm.service"
  : > "$MOCK_LOG"
  run bash "$REPO_ROOT/coding-vm/provision.sh"
  [ "$status" -eq 0 ]
  grep -q "ubuntu-desktop-minimal" "$MOCK_LOG"
  grep -q "gnome-remote-desktop" "$MOCK_LOG"
}

@test "coding-vm provision installs headless packages without desktop when GUI disabled" {
  touch "$MOCK_TMPDIR/kvm"
  export CODING_VM_TEST_MODE="1"
  export CODING_VM_KVM_DEVICE="$MOCK_TMPDIR/kvm"
  export CODING_VM_SKIP_APT="0"
  export CODING_VM_USER="testuser"
  export CODING_VM_GUI="0"
  unset CODING_VM_RDP_USER
  unset CODING_VM_RDP_PASSWORD
  export CODING_VM_RDP_ENV_FILE="$MOCK_TMPDIR/no-rdp.env"
  : > "$MOCK_LOG"
  run bash "$REPO_ROOT/coding-vm/provision.sh"
  [ "$status" -eq 0 ]
  grep -q "^apt-get install" "$MOCK_LOG"
  grep -q "qemu-guest-agent" "$MOCK_LOG"
  ! grep -q "ubuntu-desktop-minimal" "$MOCK_LOG"
  ! grep -q "^apt-get install.*gnome-remote-desktop" "$MOCK_LOG"
}

@test "coding-vm provision disables GUI services when headless" {
  touch "$MOCK_TMPDIR/kvm"
  export CODING_VM_TEST_MODE="1"
  export CODING_VM_KVM_DEVICE="$MOCK_TMPDIR/kvm"
  export CODING_VM_SKIP_APT="1"
  export CODING_VM_USER="testuser"
  export CODING_VM_GUI="0"
  unset CODING_VM_RDP_USER
  unset CODING_VM_RDP_PASSWORD
  export CODING_VM_RDP_ENV_FILE="$MOCK_TMPDIR/no-rdp.env"
  : > "$MOCK_LOG"
  run bash "$REPO_ROOT/coding-vm/provision.sh"
  [ "$status" -eq 0 ]
  grep -q "multi-user.target" "$MOCK_LOG"
  grep -q "disable.*gdm" "$MOCK_LOG"
}

@test "coding-vm provision enables graphical target and display manager when GUI enabled" {
  touch "$MOCK_TMPDIR/kvm"
  export CODING_VM_TEST_MODE="1"
  export CODING_VM_KVM_DEVICE="$MOCK_TMPDIR/kvm"
  export CODING_VM_SKIP_APT="1"
  export CODING_VM_USER="testuser"
  export CODING_VM_GUI="1"
  unset CODING_VM_RDP_USER
  unset CODING_VM_RDP_PASSWORD
  unset MOCK_SYSTEMCTL_FAIL
  export CODING_VM_RDP_ENV_FILE="$MOCK_TMPDIR/no-rdp.env"
  export CODING_VM_DM_LINK="$MOCK_TMPDIR/dm-gui.service"
  touch "$MOCK_TMPDIR/gdm.service"
  export CODING_VM_GDM_FRAGMENT="$MOCK_TMPDIR/gdm.service"
  rm -f "$MOCK_TMPDIR/dm-gui.service"
  : > "$MOCK_LOG"
  run bash "$REPO_ROOT/coding-vm/provision.sh"
  [ "$status" -eq 0 ]
  grep -q "graphical.target" "$MOCK_LOG"
  grep -q "start display-manager" "$MOCK_LOG"
  ! grep -q "disable.*gdm" "$MOCK_LOG"
  [ -L "$MOCK_TMPDIR/dm-gui.service" ]
}

@test "coding-vm provision keeps an existing display-manager registration" {
  touch "$MOCK_TMPDIR/kvm"
  export CODING_VM_TEST_MODE="1"
  export CODING_VM_KVM_DEVICE="$MOCK_TMPDIR/kvm"
  export CODING_VM_SKIP_APT="1"
  export CODING_VM_USER="testuser"
  export CODING_VM_GUI="1"
  unset CODING_VM_RDP_USER
  unset CODING_VM_RDP_PASSWORD
  unset MOCK_SYSTEMCTL_FAIL
  export CODING_VM_RDP_ENV_FILE="$MOCK_TMPDIR/no-rdp.env"
  export CODING_VM_DM_LINK="$MOCK_TMPDIR/dm-keep.service"
  touch "$MOCK_TMPDIR/gdm.service"
  export CODING_VM_GDM_FRAGMENT="$MOCK_TMPDIR/gdm.service"
  ln -sf "$MOCK_TMPDIR/gdm.service" "$MOCK_TMPDIR/dm-keep.service"
  : > "$MOCK_LOG"
  run bash "$REPO_ROOT/coding-vm/provision.sh"
  [ "$status" -eq 0 ]
  [ "$(readlink "$MOCK_TMPDIR/dm-keep.service")" = "$MOCK_TMPDIR/gdm.service" ]
  grep -q "start display-manager" "$MOCK_LOG"
}

@test "coding-vm provision skips RDP setup when headless even with credentials" {
  touch "$MOCK_TMPDIR/kvm"
  export CODING_VM_TEST_MODE="1"
  export CODING_VM_KVM_DEVICE="$MOCK_TMPDIR/kvm"
  export CODING_VM_SKIP_APT="1"
  export CODING_VM_USER="testuser"
  export CODING_VM_GUI="0"
  export CODING_VM_RDP_USER="rdpuser"
  export CODING_VM_RDP_PASSWORD="fixture-pass"
  export CODING_VM_RDP_CERT_DIR="$MOCK_TMPDIR/certs-headless"
  export CODING_VM_RDP_ENV_FILE="$MOCK_TMPDIR/no-rdp.env"
  : > "$MOCK_LOG"
  run bash "$REPO_ROOT/coding-vm/provision.sh"
  [ "$status" -eq 0 ]
  ! grep -q "^grdctl " "$MOCK_LOG"
}

@test "coding-vm install passes GUI flag to guest" {
  _install_env
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n200  home-assistant       running    4096              32.00 12345'
  export CODING_VM_GUI="0"
  run bash "$REPO_ROOT/coding-vm/install.sh"
  [ "$status" -eq 0 ]
  grep -q "CODING_VM_GUI=0" "$MOCK_LOG"
}

@test "coding-vm install defaults to headless guest flag" {
  _install_env
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n200  home-assistant       running    4096              32.00 12345'
  unset CODING_VM_GUI
  run bash "$REPO_ROOT/coding-vm/install.sh"
  [ "$status" -eq 0 ]
  grep -q "CODING_VM_GUI=0" "$MOCK_LOG"
}

# -------------------------------------------------------------------
# coding-vm/enable-gui.sh and coding-vm/disable-gui.sh (host-side,
# re-provision an existing VM to toggle the desktop + RDP stack)
# -------------------------------------------------------------------

_gui_env() {
  _install_env
  unset CODING_VM_RDP_USER
  unset CODING_VM_RDP_PASSWORD
  unset MOCK_QM_CONFIG_201
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n201  code                   running    12288             80.00 12345'
  export MOCK_QM_STATUS="status: running"
  touch "$CODING_VM_PROVISION_KEY_FILE"
}

@test "coding-vm enable-gui fails without RDP credentials" {
  _gui_env
  run bash "$REPO_ROOT/coding-vm/enable-gui.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"RDP"* ]]
  ! grep -q "^scp " "$MOCK_LOG"
}

@test "coding-vm enable-gui fails when VM is missing" {
  _gui_env
  export CODING_VM_RDP_USER="rdpuser"
  export CODING_VM_RDP_PASSWORD="s3cret-xyz-123"
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n200  home-assistant       running    4096              32.00 12345'
  run bash "$REPO_ROOT/coding-vm/enable-gui.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"code"* ]]
  ! grep -q "^scp " "$MOCK_LOG"
}

@test "coding-vm enable-gui provisions desktop with GUI=1 without leaking secret" {
  _gui_env
  export CODING_VM_RDP_USER="rdpuser"
  export CODING_VM_RDP_PASSWORD="s3cret-xyz-123"
  export MOCK_QM_CONFIG_201=$'ciuser: coder\ncores: 8\nmemory: 12288'
  run bash "$REPO_ROOT/coding-vm/enable-gui.sh"
  [ "$status" -eq 0 ]
  grep -q "^scp .*provision.sh" "$MOCK_LOG"
  grep -q "coding-vm-rdp.env" "$MOCK_LOG"
  grep -q "CODING_VM_GUI=1" "$MOCK_LOG"
  grep -q "coder@10.0.0.10" "$MOCK_LOG"
  grep -q -- "--check-only" "$MOCK_LOG"
  ! grep -q "s3cret-xyz-123" "$MOCK_LOG"
}

@test "coding-vm enable-gui starts a stopped VM before provisioning" {
  _gui_env
  export CODING_VM_RDP_USER="rdpuser"
  export CODING_VM_RDP_PASSWORD="s3cret-xyz-123"
  export MOCK_QM_STATUS="status: stopped"
  run bash "$REPO_ROOT/coding-vm/enable-gui.sh"
  [ "$status" -eq 0 ]
  grep -q "^qm start" "$MOCK_LOG"
  grep -q "CODING_VM_GUI=1" "$MOCK_LOG"
}

@test "coding-vm disable-gui provisions headless with GUI=0" {
  _gui_env
  run bash "$REPO_ROOT/coding-vm/disable-gui.sh"
  [ "$status" -eq 0 ]
  grep -q "^scp .*provision.sh" "$MOCK_LOG"
  grep -q "CODING_VM_GUI=0" "$MOCK_LOG"
  ! grep -q "coding-vm-rdp.env" "$MOCK_LOG"
  grep -q -- "--check-only" "$MOCK_LOG"
}

@test "coding-vm disable-gui fails when VM is missing" {
  _gui_env
  export MOCK_QM_LIST=$'VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n200  home-assistant       running    4096              32.00 12345'
  run bash "$REPO_ROOT/coding-vm/disable-gui.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"code"* ]]
  ! grep -q "^scp " "$MOCK_LOG"
}
