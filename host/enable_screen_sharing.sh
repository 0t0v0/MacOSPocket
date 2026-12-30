#!/usr/bin/env bash
# Configures a physical Mac to accept connections from macOS Pocket.
# Run on your Mac: bash host/enable_screen_sharing.sh
set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "This script is intended to run on macOS." >&2
  exit 1
fi

echo "==> Checking macOS Screen Sharing (RFB / ARD)..."
if launchctl list com.apple.screensharing >/dev/null 2>&1; then
  echo "Screen Sharing daemon is loaded."
else
  echo "Enabling Screen Sharing (requires administrator password)..."
  sudo launchctl load -w /System/Library/LaunchDaemons/com.apple.screensharing.plist 2>/dev/null || true
fi

# Check whether port 5900 is listening
if lsof -nP -iTCP:5900 -sTCP:LISTEN >/dev/null 2>&1; then
  echo "OK: TCP port 5900 is listening."
else
  echo "NOTE: Port 5900 is not listening yet. On macOS 13+, Apple requires enabling"
  echo "      Screen Sharing interactively:"
  echo "      System Settings -> General -> Sharing -> Screen Sharing (ON)"
fi

echo
echo "==> Connection details for macOS Pocket:"
LOCAL_HOST="$(scutil --get LocalHostName 2>/dev/null || hostname -s).local"
LAN_IF="$(route get default 2>/dev/null | awk '/interface:/{print $2}')"
LAN_IP="${LAN_IF:+$(ipconfig getifaddr "$LAN_IF" 2>/dev/null || true)}"
MAC_ADDR="${LAN_IF:+$(ifconfig "$LAN_IF" 2>/dev/null | awk '/ether/{print $2}')}"

echo "  Bonjour Hostname : ${LOCAL_HOST}"
echo "  LAN IP           : ${LAN_IP:-<not detected>}"
echo "  RFB Port         : 5900"
echo "  macOS Short User : $(whoami)"
echo "  MAC (Wake-on-LAN): ${MAC_ADDR:-<not detected>}"
if command -v tailscale >/dev/null 2>&1; then
  TS_IP="$(tailscale ip -4 2>/dev/null | head -1 || true)"
  [[ -n "$TS_IP" ]] && echo "  Tailscale IP     : ${TS_IP} (safe for remote access away from home)"
fi

echo
echo "Tips:"
echo "  1. In macOS Pocket, pick 'macOS user account' (ARD type 30) with username '$(whoami)'"
echo "     and your macOS login password."
echo "  2. For direct file transfers, also enable System Settings -> General -> Sharing -> File Sharing."
echo "  3. For Wake-on-LAN: System Settings -> Energy / Battery -> Wake for network access -> Always."
