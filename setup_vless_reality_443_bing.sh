#!/usr/bin/env bash
# VLESS + Reality (xtls-rprx-vision) on port 443 with SNI=www.cloudflare.com (default)
# - Ubuntu 24.04 (amd64) friendly
# - No certificate needed (Reality)
# - First run generates and persists keys/UUID/shortId to /usr/local/etc/xray/reality.env
# - Subsequent runs reuse persisted values (idempotent)
# - Includes automatic verification and prints import URL + YAML snippet for Clash Meta (Verge/CFA)

set -euo pipefail

require_root() {
  if [[ $EUID -ne 0 ]]; then
    echo "[ERROR] Please run as root. Example: sudo -i && bash $0" >&2
    exit 1
  fi
}

log() { printf "\033[1;32m[INFO]\033[0m %s\n" "$*"; }
warn() { printf "\033[1;33m[WARN]\033[0m %s\n" "$*"; }
err()  { printf "\033[1;31m[ERR ]\033[0m %s\n" "$*"; }
pcmd(){ printf "\033[36m$ %s\033[0m\n" "$*"; }

require_root

# -------- Config --------
PORT=443
# Reality needs a real destination for handshake mapping; default to Cloudflare
DEST="www.cloudflare.com:443"
SERVER_NAME="www.cloudflare.com"

XRAY_BIN="/usr/local/bin/xray"
XRAY_DIR="/usr/local/etc/xray"
ENV_FILE="${XRAY_DIR}/reality.env"
CONFIG_FILE="${XRAY_DIR}/config.json"

mkdir -p "$XRAY_DIR"

log "Installing dependencies"
apt-get update -y
apt-get install -y curl jq uuid-runtime ca-certificates openssl

# -------- Install Xray (Reality requires Xray, not v2ray) --------
# Prefer existing xray in PATH if present
if command -v xray >/dev/null 2>&1; then
  XRAY_BIN="$(command -v xray)"
fi

if ! command -v "$XRAY_BIN" >/dev/null 2>&1; then
  log "Installing Xray core"
  bash -c "$(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)"
else
  log "Xray already installed"
fi

# -------- First-run persistent parameters --------
gen_keys() {
  UUID="$(uuidgen)"
  local tries=0
  PRIVKEY=""; PUBKEY=""
  while [[ $tries -lt 5 ]]; do
    KEYS_OUTPUT="$($XRAY_BIN x25519 2>&1 || true)"
    # Try parsing new labels (PrivateKey/Password) or legacy (Public key/PublicKey)
    PRIVKEY="$(printf "%s\n" "$KEYS_OUTPUT" | awk -F':' '/^PrivateKey/{gsub(/^[ \t]+|[ \t]+$/, "", $2); print $2}' | head -n1)"
    if [[ -z "$PRIVKEY" ]]; then
      PRIVKEY="$(printf "%s\n" "$KEYS_OUTPUT" | awk -F':' '/^Private key/{gsub(/^[ \t]+|[ \t]+$/, "", $2); print $2}' | head -n1)"
    fi
    # Public may be labeled as Password (Reality) or PublicKey/Public key
    PUBKEY="$(printf "%s\n" "$KEYS_OUTPUT" | awk -F':' '/^Password/{gsub(/^[ \t]+|[ \t]+$/, "", $2); print $2}' | head -n1)"
    if [[ -z "$PUBKEY" ]]; then
      PUBKEY="$(printf "%s\n" "$KEYS_OUTPUT" | awk -F':' '/^PublicKey/{gsub(/^[ \t]+|[ \t]+$/, "", $2); print $2}' | head -n1)"
    fi
    if [[ -z "$PUBKEY" ]]; then
      PUBKEY="$(printf "%s\n" "$KEYS_OUTPUT" | awk -F':' '/^Public key/{gsub(/^[ \t]+|[ \t]+$/, "", $2); print $2}' | head -n1)"
    fi
    # Fallback: greedy token extraction
    if [[ -z "$PRIVKEY" || -z "$PUBKEY" ]]; then
      local tokens
      tokens="$(printf "%s\n" "$KEYS_OUTPUT" | grep -oE '[A-Za-z0-9_\-]{40,}' | head -n2 | tr '\n' ' ')"
      if [[ -z "$PRIVKEY" ]]; then PRIVKEY="${tokens%% *}"; fi
      if [[ -z "$PUBKEY" ]];  then PUBKEY="${tokens#* }"; fi
    fi
    if [[ -n "$PRIVKEY" && -n "$PUBKEY" ]]; then break; fi
    tries=$((tries+1))
    sleep 0.2
  done
  SHORT_ID="$(openssl rand -hex 8 | cut -c1-8)"
}

write_env() {
  cat >"$ENV_FILE" <<EOF
# Persisted Reality parameters (DO NOT SHARE PRIVATE KEY)
export UUID="${UUID}"
export PRIVKEY="${PRIVKEY}"
export PUBKEY="${PUBKEY}"
export SHORT_ID="${SHORT_ID}"
export DEST="${DEST}"
export SERVER_NAME="${SERVER_NAME}"
export PORT="${PORT}"
EOF
  chmod 600 "$ENV_FILE"
}

validate_env() {
  local missing=0
  [[ -n "${UUID:-}" ]]     || missing=1
  [[ -n "${PRIVKEY:-}" ]]  || missing=1
  [[ -n "${PUBKEY:-}" ]]   || missing=1
  [[ -n "${SHORT_ID:-}" ]] || missing=1
  return $missing
}

if [[ ! -f "$ENV_FILE" ]]; then
  log "Generating persistent Reality parameters (first run)"
  gen_keys
  if ! validate_env; then
    err "Failed to generate keys/UUID"
    exit 1
  fi
  write_env
  log "Saved parameters to $ENV_FILE"
else
  log "Loading existing Reality parameters"
  # shellcheck disable=SC1090
  source "$ENV_FILE"
  # Optional: override SNI/dest even if env exists (SNI_PRESET has highest priority)
  if [[ -n "${SNI_PRESET:-}" ]]; then
    case "${SNI_PRESET}" in
      cloudflare) SERVER_NAME="www.cloudflare.com"; DEST="www.cloudflare.com:443";;
      microsoft)  SERVER_NAME="www.microsoft.com";  DEST="www.microsoft.com:443";;
      bing)       SERVER_NAME="www.bing.com";       DEST="www.bing.com:443";;
      *)          SERVER_NAME="${SNI_PRESET}";      DEST="${SNI_PRESET}:443";;
    esac
    write_env; source "$ENV_FILE"
    log "Applied SNI preset: SERVER_NAME=$SERVER_NAME DEST=$DEST"
  fi
  if ! validate_env; then
    warn "Existing env is incomplete; regenerating keys"
    gen_keys
    write_env
    # reload
    source "$ENV_FILE"
  fi
fi

# -------- Sanitize and repair keys if needed --------
trim_ws(){ sed -e 's/^\s\+//' -e 's/\s\+$//' ; }
UUID="$(printf "%s" "$UUID" | trim_ws)"
PRIVKEY="$(printf "%s" "$PRIVKEY" | trim_ws)"
PUBKEY="$(printf "%s" "$PUBKEY" | tr -d '[:space:]')"
SHORT_ID="$(printf "%s" "$SHORT_ID" | trim_ws)"

# If PUBKEY length invalid, try to derive from PRIVKEY
PBK_LEN_BYTES="$(python3 - <<'PY'
import base64,sys,os
pbk=os.environ.get('PUBKEY','').strip().replace('+','-').replace('/','_').rstrip('=')
pad=(-len(pbk))%4
try:
    b=base64.urlsafe_b64decode(pbk+('='*pad))
    print(len(b))
except Exception:
    print(-1)
PY
)"
if [[ "$PBK_LEN_BYTES" -ne 32 ]]; then
  warn "PUBKEY appears invalid (decoded len=$PBK_LEN_BYTES). Attempting to derive from PRIVKEY."
  DERIVED_OUT="$($XRAY_BIN x25519 -i "$PRIVKEY" 2>&1 || true)"
  DERIVED_PUB="$(printf "%s\n" "$DERIVED_OUT" | awk -F':' '/^Password/{gsub(/^[ \t]+|[ \t]+$/, "", $2); print $2}' | head -n1)"
  if [[ -z "$DERIVED_PUB" ]]; then
    DERIVED_PUB="$(printf "%s\n" "$DERIVED_OUT" | awk -F':' '/^PublicKey/{gsub(/^[ \t]+|[ \t]+$/, "", $2); print $2}' | head -n1)"
  fi
  if [[ -z "$DERIVED_PUB" ]]; then
    DERIVED_PUB="$(printf "%s\n" "$DERIVED_OUT" | awk -F':' '/^Public key/{gsub(/^[ \t]+|[ \t]+$/, "", $2); print $2}' | head -n1)"
  fi
  if [[ -n "$DERIVED_PUB" ]]; then
    PUBKEY="$DERIVED_PUB"
    write_env
    source "$ENV_FILE"
    log "Repaired PUBKEY from private key."
  else
    warn "Could not derive PUBKEY from PRIVKEY; continuing with current value."
  fi
fi

# -------- Write Xray config --------
log "Params summary (redacted): UUID=${UUID}, SHORT_ID=${SHORT_ID}, PRIVKEY.len=$(printf "%s" "$PRIVKEY" | wc -c | tr -d ' '), PUBKEY.len=$(printf "%s" "$PUBKEY" | wc -c | tr -d ' ')"
log "Writing Xray config to $CONFIG_FILE"
cat >"$CONFIG_FILE" <<EOF
{
  "log": { "loglevel": "warning" },
  "inbounds": [
    {
      "tag": "vless-reality",
      "listen": "0.0.0.0",
      "port": ${PORT},
      "protocol": "vless",
      "settings": {
        "clients": [
          { "id": "${UUID}", "flow": "xtls-rprx-vision", "email": "user@reality" }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "show": false,
          "dest": "${DEST}",
          "xver": 0,
          "serverNames": ["${SERVER_NAME}"],
          "privateKey": "${PRIVKEY}",
          "shortIds": ["${SHORT_ID}"]
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": ["http", "tls"]
      }
    }
  ],
  "outbounds": [
    { "protocol": "freedom", "tag": "direct" },
    { "protocol": "blackhole", "tag": "blocked" }
  ]
}
EOF

# -------- Basic validation of config (JSON) --------
if ! jq empty <"$CONFIG_FILE" >/dev/null 2>&1; then
  err "Config JSON is invalid: $CONFIG_FILE"
  exit 2
fi

# Sanity check: ensure privateKey is non-empty in JSON
PK_IN_JSON="$(jq -r '.inbounds[0].streamSettings.realitySettings.privateKey // ""' "$CONFIG_FILE" 2>/dev/null || true)"
if [[ -z "$PK_IN_JSON" ]]; then
  err "Config sanity check failed: privateKey is empty in $CONFIG_FILE"
  # Try to regenerate once
  gen_keys && write_env
  source "$ENV_FILE"
  # Rewrite config with refreshed values
  cat >"$CONFIG_FILE" <<EOF
{
  "log": { "loglevel": "warning" },
  "inbounds": [
    {
      "tag": "vless-reality",
      "listen": "0.0.0.0",
      "port": ${PORT},
      "protocol": "vless",
      "settings": {
        "clients": [
          { "id": "${UUID}", "flow": "xtls-rprx-vision", "email": "user@reality" }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "show": false,
          "dest": "${DEST}",
          "xver": 0,
          "serverNames": ["${SERVER_NAME}"],
          "privateKey": "${PRIVKEY}",
          "shortIds": ["${SHORT_ID}"]
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": ["http", "tls"]
      }
    }
  ],
  "outbounds": [
    { "protocol": "freedom", "tag": "direct" },
    { "protocol": "blackhole", "tag": "blocked" }
  ]
}
EOF
  PK_IN_JSON="$(jq -r '.inbounds[0].streamSettings.realitySettings.privateKey // ""' "$CONFIG_FILE" 2>/dev/null || true)"
  if [[ -z "$PK_IN_JSON" ]]; then
    err "Still empty privateKey after regeneration; aborting"
    exit 2
  fi
fi

# -------- Pre-verify config syntactically with xray --------
PASS=true
if ! "$XRAY_BIN" -test -config "$CONFIG_FILE" >/tmp/xray_config_test.log 2>&1; then
  warn "xray -test failed; attempting to self-heal if privateKey missing"
  if grep -qi "empty \"privateKey\"" /tmp/xray_config_test.log; then
    warn "Detected empty privateKey. Regenerating keys and rewriting config."
    gen_keys && write_env
    # Reload vars
    # shellcheck disable=SC1090
    source "$ENV_FILE"
    # Rewrite config
    cat >"$CONFIG_FILE" <<EOF
{
  "log": { "loglevel": "warning" },
  "inbounds": [
    {
      "tag": "vless-reality",
      "listen": "0.0.0.0",
      "port": ${PORT},
      "protocol": "vless",
      "settings": {
        "clients": [
          { "id": "${UUID}", "flow": "xtls-rprx-vision", "email": "user@reality" }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "show": false,
          "dest": "${DEST}",
          "xver": 0,
          "serverNames": ["${SERVER_NAME}"],
          "privateKey": "${PRIVKEY}",
          "shortIds": ["${SHORT_ID}"]
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": ["http", "tls"]
      }
    }
  ],
  "outbounds": [
    { "protocol": "freedom", "tag": "direct" },
    { "protocol": "blackhole", "tag": "blocked" }
  ]
}
EOF
    if ! "$XRAY_BIN" -test -config "$CONFIG_FILE" >/tmp/xray_config_test.log 2>&1; then
      err "Config still invalid after key regeneration"
      cat /tmp/xray_config_test.log || true
      PASS=false
    fi
  else
    err "xray -test failed with other error:"; cat /tmp/xray_config_test.log || true
    PASS=false
  fi
fi

# -------- Service management (start only if config passed test) --------
if [[ "$PASS" == true ]]; then
  setcap 'cap_net_bind_service=+ep' "$XRAY_BIN" || true
  systemctl daemon-reload
  systemctl enable xray >/dev/null 2>&1 || true
  systemctl restart xray
  sleep 1
fi

# -------- Firewall (UFW) --------
if command -v ufw >/dev/null 2>&1; then
  ufw allow "${PORT}/tcp" >/dev/null 2>&1 || true
fi

# -------- Enable BBR (harmless if already set) --------
BBR_CONF="/etc/sysctl.d/99-bbr.conf"
cat >"$BBR_CONF" <<'EOF'
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
EOF
sysctl -p "$BBR_CONF" >/dev/null 2>&1 || true

check_active() {
  if systemctl is-active --quiet xray; then
    log "systemd: xray is active"
  else
    err "systemd: xray is NOT active"
    PASS=false
  fi
}

check_port() {
  if ss -lntp | awk '{print $4" "$6}' | grep -qE ":${PORT} .*xray"; then
    log "port:${PORT} is listening by xray"
  else
    warn "port:${PORT} not found bound to xray (checking all listeners)"
    if ss -lnt | grep -q ":${PORT} "; then
      warn "port:${PORT} is listening, but not attributed to xray"
    else
      err "port:${PORT} is NOT listening"
      PASS=false
    fi
  fi
}

check_logs() {
  if journalctl -u xray -n 50 --no-pager 2>/dev/null | grep -qiE "error|failed|invalid"; then
    warn "xray recent logs contain warnings/errors (review below)"
    journalctl -u xray -n 50 --no-pager | sed -n '1,50p' || true
  else
    log "xray recent logs look clean"
  fi
}

check_active
check_port
check_logs

if [[ "$PASS" != true ]]; then
  err "Verification FAILED. Collecting diagnostics..."
  echo "---- Diagnostics: reality.env (redacted) ----"
  if [[ -f "$ENV_FILE" ]]; then
    grep -E '^(export (UUID|PUBKEY|SHORT_ID|SERVER_NAME|PORT|DEST)=)' "$ENV_FILE" | sed 's/^export //'
    echo "PRIVKEY.len=$(printf "%s" "${PRIVKEY:-}" | wc -c | tr -d ' ') (hidden)"
  else
    echo "Missing env file: $ENV_FILE"
  fi
  echo "---- Diagnostics: config.json key lengths ----"
  jq ' .inbounds[0].streamSettings.realitySettings | {havePrivateKey: (.privateKey!=null and (.privateKey|length)>0), privateKeyLen: (.privateKey|length), shortIds: .shortIds, serverNames: .serverNames } ' "$CONFIG_FILE" 2>/dev/null || echo "cannot read $CONFIG_FILE"
  echo "---- Diagnostics: xray -test output ----"
  cat /tmp/xray_config_test.log 2>/dev/null || echo "no test log"
  echo "---- Diagnostics: systemd status (last 60 lines) ----"
  systemctl --no-pager -l status xray | tail -n 60 || true
  echo "---- Diagnostics: journal (last 120 lines) ----"
  journalctl -u xray -n 120 --no-pager || true
  echo "---- Diagnostics: listeners on :${PORT} ----"
  ss -lntp | grep ":${PORT} " || true
  err "Verification FAILED. See diagnostics above."
  exit 3
fi

log "Verification PASSED. Service is up on port ${PORT}."
echo "---- Service status (short) ----"
systemctl --no-pager -l status xray | sed -n '1,60p' || true

# -------- Output client config (URL + YAML) --------
PUBIP="$(curl -s https://api.ipify.org || curl -s ifconfig.me || hostname -I | awk '{print $1}')"
NAME="vless_reality_${PUBIP}_${PORT}"
VLESS_URL="vless://${UUID}@${PUBIP}:${PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${SERVER_NAME}&fp=chrome&pbk=${PUBKEY}&sid=${SHORT_ID}&type=tcp#${NAME}"

echo
echo "===== Import URL (Clash Verge / Meta) ====="
echo "${VLESS_URL}"
echo "=========================================="

# -------- Save full YAML + URL to disk for subscription import --------
SUB_DIR="/opt/clash-sub"
install -d "$SUB_DIR"
cat >"$SUB_DIR/clash.yaml" <<EOF
port: 7890
socks-port: 7891
mode: rule
allow-lan: true
log-level: info
ipv6: false

proxies:
  - name: ${NAME}
    type: vless
    server: ${PUBIP}
    port: ${PORT}
    uuid: ${UUID}
    udp: true
    tls: true
    network: tcp
    flow: xtls-rprx-vision
    servername: ${SERVER_NAME}
    reality-opts:
      public-key: ${PUBKEY}
      short-id: ${SHORT_ID}
    client-fingerprint: chrome

proxy-groups:
  - name: PROXY
    type: select
    proxies: ["${NAME}", "DIRECT"]

rules:
  - MATCH,PROXY
EOF
printf '%s\n' "$VLESS_URL" > "$SUB_DIR/url.txt"

cat <<YAML

# ---- Node snippet for Clash Meta (add under proxies) ----
- name: ${NAME}
  type: vless
  server: ${PUBIP}
  port: ${PORT}
  uuid: ${UUID}
  udp: true
  tls: true
  network: tcp
  flow: xtls-rprx-vision
  servername: ${SERVER_NAME}
  reality-opts:
    public-key: ${PUBKEY}
    short-id: ${SHORT_ID}
  client-fingerprint: chrome

# ---- Minimal working profile (can be used as a full YAML) ----
port: 7890
socks-port: 7891
redir-port: 0
mixed-port: 0
mode: rule
allow-lan: true
log-level: info
ipv6: false

proxies:
  - name: ${NAME}
    type: vless
    server: ${PUBIP}
    port: ${PORT}
    uuid: ${UUID}
    udp: true
    tls: true
    network: tcp
    flow: xtls-rprx-vision
    servername: ${SERVER_NAME}
    reality-opts:
      public-key: ${PUBKEY}
      short-id: ${SHORT_ID}
    client-fingerprint: chrome

proxy-groups:
  - name: PROXY
    type: select
    proxies: ["${NAME}", "DIRECT"]

rules:
  - MATCH,PROXY
YAML

log "Done. Files:"
echo "  Env:    ${ENV_FILE}"
echo "  Config: ${CONFIG_FILE}"
echo "  YAML:   ${SUB_DIR}/clash.yaml"
echo "  URL:    ${SUB_DIR}/url.txt"

echo
echo "How to import in Clash Verge (URL-only UI):"
echo "  1) Temporarily host YAML: (cd $SUB_DIR && python3 -m http.server 8088 --bind 0.0.0.0)"
echo "  2) In Verge Profiles → Add → URL, enter: http://$PUBIP:8088/clash.yaml"
echo "  3) After import, stop the temporary server (Ctrl+C)."

echo
echo "Manual checks:"
echo "  - Syntax check:     $XRAY_BIN -test -config $CONFIG_FILE"
echo "  - Service status:   systemctl status xray --no-pager"
echo "  - Recent logs:      journalctl -u xray -n 100 --no-pager"
echo "  - Port listening:   ss -lntp | grep :$PORT"

echo
echo "Next steps (recommended):"
echo "  - Import the subscription YAML in Clash Verge using the temporary HTTP above."
echo "  - Or copy the vless URL from ${SUB_DIR}/url.txt and import via node-link capable clients."
echo "  - If connection fails, run: journalctl -u xray -e and rerun this script for auto-diagnostics."

echo
echo "Quick copy-paste commands (colored):"
pcmd "xray -test -config $CONFIG_FILE"
pcmd "systemctl status xray --no-pager"
pcmd "journalctl -u xray -n 100 --no-pager"
pcmd "ss -lntp | grep :$PORT"
pcmd "bash scripts/client_test_vless_reality.sh '$VLESS_URL'"
pcmd "cd $SUB_DIR && python3 -m http.server 8088 --bind 0.0.0.0"
echo "Then import: http://$PUBIP:8088/clash.yaml"
