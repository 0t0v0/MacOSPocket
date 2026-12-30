#!/usr/bin/env bash
# Boots a genuine Apple Silicon macOS virtual machine on a Mac using Apple's
# Virtualization.framework (via Tart) and exposes its real graphical boot & desktop
# over VNC for macOS Pocket on iPhone.
#
# Usage:
#   bash host/tart_macos_vm.sh [vm-name] [oci-image]
#
# Example:
#   bash host/tart_macos_vm.sh pocket-mac ghcr.io/cirruslabs/macos-sequoia-base:latest
set -euo pipefail

if [[ "$(uname -s)" != "Darwin" || "$(uname -m)" != "arm64" ]]; then
  echo "Apple Silicon macOS is required to run Virtualization.framework macOS VMs." >&2
  exit 1
fi

VM_NAME="${1:-pocket-mac}"
IMAGE="${2:-ghcr.io/cirruslabs/macos-sequoia-base:latest}"
CPU_CORES="${POCKET_VM_CPU:-4}"
RAM_MB="${POCKET_VM_RAM_MB:-8192}"
DISPLAY_RES="${POCKET_VM_DISPLAY:-1440x900}"

if ! command -v tart >/dev/null 2>&1; then
  echo "Tart is not installed. Installing via Homebrew..."
  if ! command -v brew >/dev/null 2>&1; then
    echo "Homebrew not found. Install Homebrew first (https://brew.sh), then run:" >&2
    echo "  brew install cirruslabs/cli/tart" >&2
    exit 1
  fi
  brew install cirruslabs/cli/tart
fi

if ! tart list --quiet | grep -qx "$VM_NAME"; then
  echo "==> Cloning genuine macOS VM image: $IMAGE -> $VM_NAME"
  tart clone "$IMAGE" "$VM_NAME"
  tart set "$VM_NAME" --cpu "$CPU_CORES" --memory "$RAM_MB" --display "$DISPLAY_RES"
fi

LAN_IF="$(route get default 2>/dev/null | awk '/interface:/{print $2}')"
LAN_IP="${LAN_IF:+$(ipconfig getifaddr "$LAN_IF" 2>/dev/null || true)}"

echo "==> Starting genuine macOS VM '$VM_NAME' (${CPU_CORES} vCPU, ${RAM_MB} MB RAM, ${DISPLAY_RES})"
echo "    Connect from macOS Pocket on your iPhone to:"
echo "      Host: ${LAN_IP:-$(hostname -s).local}"
echo "      Port & password: printed below by Tart's VNC server (use 'VNC password' auth)"
echo "    Note: Cirrus base images default macOS login is admin / admin."
echo

exec tart run "$VM_NAME" --vnc --no-graphics
