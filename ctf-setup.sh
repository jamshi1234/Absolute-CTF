#!/usr/bin/env bash
set -euo pipefail

TARGET_IP="${TARGET_IP:-100.110.214.195}"
SETUP_KEY="${NETBIRD_SETUP_KEY:-}"
MGMT_URL="${NETBIRD_MGMT_URL:-}"
NMAP_PORTS="${NMAP_PORTS:-22,80,443,8000,8080}"

log()  { printf '[*] %s\n' "$*"; }
warn() { printf '[!] %s\n' "$*" >&2; }
fail() {
  printf '\n[ERROR] %s\n' "$*" >&2
  printf 'Setup did NOT complete cleanly. Check NetBird ACLs, NAT/UDP relay, or Debian firewall rules.\n' >&2
  exit 1
}

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  exec sudo -E bash "$0" "$@"
fi

need_cmd() {
  command -v "$1" >/dev/null 2>&1
}

install_packages() {
  if need_cmd apt-get; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq curl ca-certificates gnupg nmap
    if ! need_cmd netbird; then
      curl -fsSL https://pkgs.netbird.io/install.sh | sh
    fi
  else
    fail "Unsupported package manager (apt-get required for automated setup)."
  fi
}

log "Checking required tools (netbird, nmap)..."
if ! need_cmd netbird || ! need_cmd nmap || ! need_cmd curl; then
  install_packages
fi

log "Ensuring NetBird service is running..."
if need_cmd systemctl; then
  systemctl enable --now netbird >/dev/null 2>&1 || true
fi

if [[ -n "$SETUP_KEY" ]]; then
  up_args=(up --setup-key "$SETUP_KEY")
  [[ -n "$MGMT_URL" ]] && up_args+=(--management-url "$MGMT_URL")
  netbird "${up_args[@]}" >/dev/null 2>&1 || netbird up >/dev/null 2>&1 || true
else
  netbird up >/dev/null 2>&1 || true
fi

# 1. Wait for a NetBird 100.x.x.x IP address
NB_IP=""
for _ in $(seq 1 15); do
  NB_IP="$(netbird status 2>/dev/null | grep -oE '100\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+' | head -n1 | cut -d/ -f1 || true)"
  if [[ -z "$NB_IP" ]]; then
    NB_IP="$(ip -4 -o addr show dev wt0 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1 || true)"
  fi
  [[ -n "$NB_IP" ]] && break
  sleep 1
done
[[ -n "$NB_IP" ]] || fail "NetBird did not assign a 100.x.x.x IP address."
log "NetBird IP assigned: ${NB_IP}"

# 2. Verify route to Debian target uses the NetBird interface
ROUTE_OUT="$(ip route get "$TARGET_IP" 2>/dev/null || true)"
[[ -n "$ROUTE_OUT" ]] || fail "No route to target ${TARGET_IP}."
echo "$ROUTE_OUT" | grep -qE 'dev wt0|dev tun|dev nb' || fail "Route to ${TARGET_IP} is not using NetBird (${ROUTE_OUT})."
log "Route verified: ${ROUTE_OUT}"

# 3. Verify NetBird peer/status reports connected state
STATUS_DETAIL="$(netbird status --detail 2>/dev/null || netbird status 2>/dev/null || true)"
echo "$STATUS_DETAIL" | grep -qiE 'connected|status: connected' || warn "Could not confirm 'Connected' text in netbird status; proceeding to live nmap check."

# 4. Require a real nmap response (host up / open or closed TCP port reply, not filtered/down)
log "Probing ${TARGET_IP} with nmap (ports: ${NMAP_PORTS})..."
NMAP_OUT="$(nmap -Pn -n --max-retries 2 --host-timeout 8s -p "$NMAP_PORTS" "$TARGET_IP" 2>&1 || true)"
echo "$NMAP_OUT"

if ! echo "$NMAP_OUT" | grep -qE 'Host is up|([0-9]+/tcp[[:space:]]+(open|closed))'; then
  fail "nmap received no valid response from ${TARGET_IP} (host unreachable or all probed ports filtered)."
fi

printf '\n============================================================\n'
printf 'SUCCESS: VPN ready and %s responded to nmap.\n' "$TARGET_IP"
printf 'Your NetBird IP: %s\n' "$NB_IP"
printf 'Try: nmap -Pn -sV %s\n' "$TARGET_IP"
printf '============================================================\n'
