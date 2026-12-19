#!/usr/bin/env bash
set -euo pipefail

SETUP_KEY="02590388-1F5D-4D74-9E16-48E5679E90C2"
TARGET_IP="100.110.214.195"
NMAP_PORTS="22,80,443,8000,8080"
MGMT_URL="${NETBIRD_MGMT_URL:-}"

log()  { printf '[*] %s\n' "$*"; }
fail() {
  printf '\n[ERROR] %s\n' "$*" >&2
  exit 1
}

# Allow players to run ./ctf-setup.sh directly without typing sudo first
if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  command -v sudo >/dev/null 2>&1 || fail "sudo is required to configure NetBird."
  exec sudo -E bash "$0" "$@"
fi

# Prevent stale environment tokens from overriding the embedded setup key
unset NB_SETUP_KEY WT_SETUP_KEY NETBIRD_SETUP_KEY || true

need_cmd() { command -v "$1" >/dev/null 2>&1; }

if ! need_cmd netbird || ! need_cmd nmap || ! need_cmd curl; then
  need_cmd apt-get || fail "apt-get is required for automatic installation."
  log "Installing prerequisites (curl, ca-certificates, gnupg, nmap)..."
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get install -y -qq curl ca-certificates gnupg nmap
  if ! need_cmd netbird; then
    log "Installing NetBird client..."
    curl -fsSL https://pkgs.netbird.io/install.sh | sh
  fi
fi

if need_cmd systemctl; then
  systemctl enable --now netbird >/dev/null 2>&1 || true
fi

# Reset any previous profile/session so it does not fall back to browser login
netbird down >/dev/null 2>&1 || true

up_args=(up --setup-key "$SETUP_KEY")
if [[ -n "$MGMT_URL" ]]; then
  up_args+=(--management-url "$MGMT_URL")
fi

log "Connecting to NetBird mesh with setup key..."
if ! UP_OUT="$(netbird "${up_args[@]}" 2>&1)"; then
  printf '%s\n' "$UP_OUT" >&2
  fail "NetBird enrollment failed (check setup key expiry, usage limit, or netbird daemon)."
fi

# 1. Confirm 100.x.x.x tunnel IP
NB_IP=""
for _ in $(seq 1 25); do
  NB_IP="$(netbird status 2>/dev/null | grep -oE '100\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+' | head -n1 | cut -d/ -f1 || true)"
  if [[ -z "$NB_IP" ]]; then
    NB_IP="$(ip -4 -o addr show dev wt0 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1 || true)"
  fi
  [[ -n "$NB_IP" ]] && break
  sleep 1
done
[[ -n "$NB_IP" ]] || fail "No NetBird 100.x.x.x IP assigned."
log "NetBird IP: ${NB_IP}"

# 2. Confirm routing to Debian target uses the NetBird interface
ROUTE_OUT="$(ip route get "$TARGET_IP" 2>/dev/null || true)"
[[ -n "$ROUTE_OUT" ]] || fail "No route to ${TARGET_IP}."
echo "$ROUTE_OUT" | grep -qE 'dev wt0|dev tun|dev nb' || fail "Route to ${TARGET_IP} is not using NetBird: ${ROUTE_OUT}"
log "Route OK: ${ROUTE_OUT}"

# 3. Require a real nmap response from Debian
log "Running nmap probe against ${TARGET_IP}..."
NMAP_OUT="$(nmap -Pn -n --max-retries 2 --host-timeout 8s -p "$NMAP_PORTS" "$TARGET_IP" 2>&1 || true)"
printf '%s\n' "$NMAP_OUT"
echo "$NMAP_OUT" | grep -qE 'Host is up|([0-9]+/tcp[[:space:]]+(open|closed))' || fail "No valid nmap response from ${TARGET_IP}."

printf '\n============================================================\n'
printf 'SUCCESS: Connected to NetBird and %s is reachable.\n' "$TARGET_IP"
printf 'Your NetBird IP: %s\n' "$NB_IP"
printf 'You can now run: nmap -Pn -sV %s\n' "$TARGET_IP"
printf '============================================================\n'
