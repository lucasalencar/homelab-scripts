#!/usr/bin/env bats

setup() {
  export MOCK_TMPDIR=$(mktemp -d)
  export MOCK_LOG="$MOCK_TMPDIR/mock.log"
  export PATH="$BATS_TEST_DIRNAME/../helpers/mocks:$PATH"
  export REPO_ROOT="$BATS_TEST_DIRNAME/../.."
  export BASH_ENV="$BATS_TEST_DIRNAME/../helpers/bypass_root.sh"
  export NVIDIA_DEBIAN_SOURCES="$MOCK_TMPDIR/debian.sources"
  export NVIDIA_MODPROBE_CONF="$MOCK_TMPDIR/blacklist-nouveau-nvidia.conf"
  export NVIDIA_DEV_DIR="$MOCK_TMPDIR/dev"
  export NVIDIA_PVE_DIR="$MOCK_TMPDIR/pve"
  export NVIDIA_UNAME_R="7.0.14-17-pve"
  export NVIDIA_CUDA_SOURCES="$MOCK_TMPDIR/cuda-debian13-x86_64.list"
  export NVIDIA_CUDA_KEYRING="$MOCK_TMPDIR/cuda-archive-keyring.gpg"
  export NVIDIA_CUDA_DIST="debian13"
  /bin/mkdir -p "$MOCK_TMPDIR/dev" "$MOCK_TMPDIR/pve"
  unset MOCK_LSPCI_OUTPUT
  unset MOCK_LSPCI_NNK_OUTPUT
  unset MOCK_NVIDIA_SMI_FAIL
  unset MOCK_SYSTEMCTL_FAIL
}

teardown() {
  rm -rf "$MOCK_TMPDIR"
  unset NVIDIA_DEBIAN_SOURCES NVIDIA_MODPROBE_CONF NVIDIA_DEV_DIR
  unset NVIDIA_PVE_DIR NVIDIA_UNAME_R
  unset NVIDIA_CUDA_SOURCES NVIDIA_CUDA_KEYRING NVIDIA_CUDA_DIST
}

_write_sources_fixture() {
  /bin/cat > "$NVIDIA_DEBIAN_SOURCES" <<'EOF'
Types: deb
URIs: http://deb.debian.org/debian/
Suites: trixie trixie-updates
Components: main contrib non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF
}

_nvidia_present() {
  export MOCK_LSPCI_OUTPUT=$'00:02.0 VGA compatible controller [0300]: Intel Corporation Raptor Lake-S UHD Graphics [8086:a782] (rev 04)\n01:00.0 VGA compatible controller [0300]: NVIDIA Corporation AD104 [GeForce RTX 4060 Ti] [10de:2788] (rev a1)'
}

_no_nvidia() {
  export MOCK_LSPCI_OUTPUT='00:02.0 VGA compatible controller [0300]: Intel Corporation Raptor Lake-S UHD Graphics [8086:a782] (rev 04)'
}

_driver_in_use() {
  export MOCK_LSPCI_NNK_OUTPUT=$'01:00.0 VGA compatible controller [0300]: NVIDIA Corporation AD104 [GeForce RTX 4060 Ti] [10de:2788] (rev a1)\n\tKernel driver in use: nvidia'
}

_fake_dev_nodes() {
  /usr/bin/touch "$NVIDIA_DEV_DIR/nvidia0" "$NVIDIA_DEV_DIR/nvidiactl" "$NVIDIA_DEV_DIR/nvidia-uvm"
}

# -------------------------------------------------------------------
# nvidia/install.sh — stage 1 (pre-reboot)
# -------------------------------------------------------------------

@test "nvidia install fails fast without an NVIDIA GPU" {
  _no_nvidia
  export MOCK_NVIDIA_SMI_FAIL="1"
  _write_sources_fixture

  run bash "$REPO_ROOT/nvidia/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"NVIDIA"* ]]
  run /bin/grep "apt-get install" "$MOCK_LOG"
  [ "$status" -ne 0 ]
}

@test "nvidia install enables non-free and installs the compute driver stack" {
  _nvidia_present
  export MOCK_NVIDIA_SMI_FAIL="1"
  _write_sources_fixture

  run bash "$REPO_ROOT/nvidia/install.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"eboot"* ]]
  [[ "$output" == *"configure.sh"* ]]
  /bin/grep -q "^apt-get update" "$MOCK_LOG"
  /bin/grep -q "nvidia-driver-cuda" "$MOCK_LOG"
  /bin/grep -q "nvidia-kernel-open-dkms" "$MOCK_LOG"
  /bin/grep -q "proxmox-headers-7.0.14-17-pve" "$MOCK_LOG"
  /bin/grep -q "pve-headers" "$MOCK_LOG"
  # pve-firmware conflicts with Debian firmware-*, so it must never be installed.
  run /bin/grep "firmware-nvidia-graphics" "$MOCK_LOG"
  [ "$status" -ne 0 ]
  /bin/grep -q "^update-initramfs" "$MOCK_LOG"
  /bin/grep -Eq '(^|[[:space:]])non-free($|[[:space:]])' "$NVIDIA_DEBIAN_SOURCES"
  /bin/grep -q "blacklist nouveau" "$NVIDIA_MODPROBE_CONF"
  /bin/grep -q "blacklist nova" "$NVIDIA_MODPROBE_CONF"
  /bin/grep -q "developer.download.nvidia.com" "$NVIDIA_CUDA_SOURCES"
  /bin/grep -q "debian13" "$NVIDIA_CUDA_SOURCES"
}

@test "nvidia install adds non-free idempotently" {
  _nvidia_present
  export MOCK_NVIDIA_SMI_FAIL="1"
  _write_sources_fixture

  run bash "$REPO_ROOT/nvidia/install.sh"
  [ "$status" -eq 0 ]
  run bash "$REPO_ROOT/nvidia/install.sh"
  [ "$status" -eq 0 ]
  count=$(/bin/grep -o "non-free" "$NVIDIA_DEBIAN_SOURCES" | /usr/bin/wc -l | /usr/bin/tr -d ' ')
  [ "$count" -eq 2 ]
}

@test "nvidia install configures the CUDA repository idempotently" {
  _nvidia_present
  export MOCK_NVIDIA_SMI_FAIL="1"
  _write_sources_fixture

  run bash "$REPO_ROOT/nvidia/install.sh"
  [ "$status" -eq 0 ]
  run bash "$REPO_ROOT/nvidia/install.sh"
  [ "$status" -eq 0 ]
  count=$(/bin/grep -c "developer.download.nvidia.com" "$NVIDIA_CUDA_SOURCES")
  [ "$count" -eq 1 ]
}

@test "nvidia install fetches the CUDA keyring when missing" {
  _nvidia_present
  export MOCK_NVIDIA_SMI_FAIL="1"
  _write_sources_fixture

  run bash "$REPO_ROOT/nvidia/install.sh"
  [ "$status" -eq 0 ]
  /bin/grep -q "^curl.*cuda-keyring" "$MOCK_LOG"
  /bin/grep -q "^dpkg -i" "$MOCK_LOG"
}

@test "nvidia install skips the keyring download when already configured" {
  _nvidia_present
  export MOCK_NVIDIA_SMI_FAIL="1"
  _write_sources_fixture
  printf 'deb [signed-by=%s] https://developer.download.nvidia.com/compute/cuda/repos/debian13/x86_64/ /\n' "$NVIDIA_CUDA_KEYRING" > "$NVIDIA_CUDA_SOURCES"
  /usr/bin/touch "$NVIDIA_CUDA_KEYRING"

  run bash "$REPO_ROOT/nvidia/install.sh"
  [ "$status" -eq 0 ]
  run /bin/grep "^curl" "$MOCK_LOG"
  [ "$status" -ne 0 ]
  run /bin/grep "^dpkg" "$MOCK_LOG"
  [ "$status" -ne 0 ]
}

@test "nvidia install purges the legacy closed stack before installing" {
  _nvidia_present
  export MOCK_NVIDIA_SMI_FAIL="1"
  _write_sources_fixture

  run bash "$REPO_ROOT/nvidia/install.sh"
  [ "$status" -eq 0 ]
  /bin/grep -q "^apt-get remove.*nvidia-kernel-dkms" "$MOCK_LOG"
  /bin/grep -q "nvidia-kernel-open-dkms" "$MOCK_LOG"
}

@test "nvidia install skips apt when the driver already works" {
  _nvidia_present
  _driver_in_use
  _fake_dev_nodes
  _write_sources_fixture

  run bash "$REPO_ROOT/nvidia/install.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"configure.sh"* ]]
  run /bin/grep "apt-get install" "$MOCK_LOG"
  [ "$status" -ne 0 ]
}

# -------------------------------------------------------------------
# nvidia/configure.sh — stage 2 (post-reboot)
# -------------------------------------------------------------------

@test "nvidia configure fails when the driver is not loaded" {
  _nvidia_present
  export MOCK_NVIDIA_SMI_FAIL="1"

  run bash "$REPO_ROOT/nvidia/configure.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"nvidia-smi"* ]] || [[ "$output" == *"driver"* ]]
}

@test "nvidia configure verifies a healthy driver and sharing model" {
  _nvidia_present
  _driver_in_use
  _fake_dev_nodes

  run bash "$REPO_ROOT/nvidia/configure.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"nvidia-smi"* ]]
  /bin/grep -q "nvidia-persistenced" "$MOCK_LOG"
}

@test "nvidia configure tolerates a missing persistenced unit" {
  _nvidia_present
  _driver_in_use
  _fake_dev_nodes
  export MOCK_SYSTEMCTL_FAIL="1"

  run bash "$REPO_ROOT/nvidia/configure.sh"
  [ "$status" -eq 0 ]
}

@test "nvidia configure fails when device nodes are missing" {
  _nvidia_present
  _driver_in_use

  run bash "$REPO_ROOT/nvidia/configure.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"/dev"* ]]
}

# -------------------------------------------------------------------
# nvidia/update.sh
# -------------------------------------------------------------------

@test "nvidia update refreshes headers and open driver and verifies" {
  _nvidia_present
  _driver_in_use
  _fake_dev_nodes
  _write_sources_fixture

  run bash "$REPO_ROOT/nvidia/update.sh"
  [ "$status" -eq 0 ]
  /bin/grep -q "^apt-get -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold update$" "$MOCK_LOG"
  /bin/grep -q "nvidia-driver-cuda" "$MOCK_LOG"
  /bin/grep -q "nvidia-kernel-open-dkms" "$MOCK_LOG"
  /bin/grep -q "proxmox-headers-7.0.14-17-pve" "$MOCK_LOG"
  run /bin/grep "firmware-nvidia-graphics" "$MOCK_LOG"
  [ "$status" -ne 0 ]
  /bin/grep -q "nvidia-smi" "$MOCK_LOG"
  /bin/grep -q "developer.download.nvidia.com" "$NVIDIA_CUDA_SOURCES"
}

# -------------------------------------------------------------------
# nvidia/lib.sh helpers
# -------------------------------------------------------------------

@test "nvidia lib detects GPU presence from lspci" {
  _nvidia_present
  run bash -c 'source "$REPO_ROOT/nvidia/lib.sh"; nvidia_detect_gpu'
  [ "$status" -eq 0 ]
  _no_nvidia
  run bash -c 'source "$REPO_ROOT/nvidia/lib.sh"; nvidia_detect_gpu'
  [ "$status" -ne 0 ]
}

@test "nvidia lib exposes CUDA repo helpers and compute packages" {
  run bash -c 'source "$REPO_ROOT/nvidia/lib.sh"; nvidia_driver_packages'
  [ "$status" -eq 0 ]
  [[ "$output" == *"nvidia-driver-cuda"* ]]
  [[ "$output" == *"nvidia-kernel-open-dkms"* ]]
  run bash -c 'source "$REPO_ROOT/nvidia/lib.sh"; nvidia_cuda_repo_line'
  [ "$status" -eq 0 ]
  [[ "$output" == *"debian13"* ]]
  [[ "$output" == *"developer.download.nvidia.com"* ]]
  [[ "$output" == *"cuda-archive-keyring.gpg"* ]]
}

# -------------------------------------------------------------------
# nvidia/README.md — operator contract
# -------------------------------------------------------------------

@test "nvidia README documents two stages, sharing model, and no Caddy" {
  /bin/grep -q "install.sh" "$REPO_ROOT/nvidia/README.md"
  /bin/grep -q "configure.sh" "$REPO_ROOT/nvidia/README.md"
  /bin/grep -q "update.sh" "$REPO_ROOT/nvidia/README.md"
  /bin/grep -q "LXC" "$REPO_ROOT/nvidia/README.md"
  /bin/grep -q "Caddy" "$REPO_ROOT/nvidia/README.md"
  /bin/grep -q "NVIDIA_DEBIAN_SOURCES" "$REPO_ROOT/nvidia/README.md"
  /bin/grep -q "CUDA" "$REPO_ROOT/nvidia/README.md"
  /bin/grep -q "nvidia-driver-cuda" "$REPO_ROOT/nvidia/README.md"
}
