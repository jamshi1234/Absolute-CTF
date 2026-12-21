#!/usr/bin/env bash
set -euo pipefail

SETUP_KEY="02590388-1F5D-4D74-9E16-48E5679E90C2"
TARGET_IP="100.110.214.195"
MGMT_URL="${NETBIRD_MGMT_URL:-}"

log()  { printf '[*] %s\n' "$*"; }
fail() {
  printf '\n[ERROR] %s\n' "$*" >&2
  exit 1
}

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  command -v sudo >/dev/null 2>&1 || fail "sudo is required to install and run NetBird."
  exec sudo -E bash "$0" "$@"
fi

unset NB_SETUP_KEY WT_SETUP_KEY NETBIRD_SETUP_KEY || true

need_cmd() { command -v "$1" >/dev/null 2>&1; }

if ! need_cmd curl || ! need_cmd netbird; then
  need_cmd apt-get || fail "This script currently supports Debian/Ubuntu/Kali (apt-get)."
  log "Installing prerequisites (curl, ca-certificates, gnupg)..."
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get install -y -qq curl ca-certificates gnupg

  if ! need_cmd netbird; then
    log "Installing NetBird client..."
    curl -fsSL https://pkgs.netbird.io/install.sh | sh
  fi
fi

log "Installing and starting the NetBird service..."
netbird service install >/dev/null 2>&1 || true
netbird service start >/dev/null 2>&1 || true
if need_cmd systemctl; then
  systemctl daemon-reload >/dev/null 2>&1 || true
  systemctl enable --now netbird >/dev/null 2>&1 || true
fi

SOCK_READY=0
for _ in $(seq 1 20); do
  if [[ -S /var/run/netbird.sock ]] || netbird status >/dev/null 2>&1; then
    SOCK_READY=1
    break
  fi
  sleep 1
done
[[ "$SOCK_READY" -eq 1 ]] || fail "NetBird daemon did not start (/var/run/netbird.sock missing)."

netbird down >/dev/null 2>&1 || true
ip link delete wt0 >/dev/null 2>&1 || true

up_args=(up --setup-key "$SETUP_KEY")
if [[ -n "$MGMT_URL" ]]; then
  up_args+=(--management-url "$MGMT_URL")
fi

log "Enrolling into NetBird mesh..."
if ! UP_OUT="$(netbird "${up_args[@]}" 2>&1)"; then
  printf '%s\n' "$UP_OUT" >&2
  fail "netbird up --setup-key failed."
fi

NB_IP=""
for _ in $(seq 1 25); do
  NB_IP="$(netbird status 2>/dev/null | grep -oE '100\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+' | head -n1 | cut -d/ -f1 || true)"
  if [[ -z "$NB_IP" ]]; then
    NB_IP="$(ip -4 -o addr show dev wt0 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1 || true)"
  fi
  [[ -n "$NB_IP" ]] && break
  sleep 1
done
[[ -n "$NB_IP" ]] || fail "No NetBird 100.x.x.x IP was assigned."
log "NetBird IP assigned: ${NB_IP}"

ROUTE_OUT="$(ip route get "$TARGET_IP" 2>/dev/null || true)"
[[ -n "$ROUTE_OUT" ]] || fail "No route to ${TARGET_IP}."
echo "$ROUTE_OUT" | grep -qE 'dev wt0|dev tun|dev nb' || fail "Route to ${TARGET_IP} is not using NetBird:${ROUTE_OUT}"
log "Route verified: ${ROUTE_OUT}"

printf '\n============================================================\n'
printf 'SUCCESS: Connected to NetBird VPN.\n'
printf 'Your NetBird IP: %s\n' "$NB_IP"
printf 'Target Debian IP: %s\n' "$TARGET_IP"
printf '============================================================\n'
