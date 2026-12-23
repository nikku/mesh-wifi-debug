#!/usr/bin/env bash
#
# Mesh‑Aware Wi‑Fi Debugger for Linux

set -euo pipefail

# ---------- 1. Configuration & defaults ----------
OUT_DIR="."
DETECT_ROLE=false
LABEL=""
REQ_TOOLS=("iw" "nmcli" "ping" "awk" "jq" "date" "ip")
SEVERITY_WARN=0
SEVERITY_ERR=1

# ---------- 2. Helper functions ----------
log() {
    local level="$1"
    local msg="$2"
    local ts
    ts=$(date +"%Y-%m-%d %H:%M:%S")
    printf "[%s] %-5s %s\n" "$ts" "$level" "$msg"
    echo "[$ts] $level $msg" >>"$LOGFILE"
}

die() {
    log "ERROR" "$1"
    exit $SEVERITY_ERR
}

warn() {
    log "WARN" "$1"
    WARNED=true
}

# ---------- 3. Pre‑flight tool check (R1) ----------
check_tools() {
    local missing=()
    for cmd in "${REQ_TOOLS[@]}"; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            missing+=("$cmd")
        fi
    done
    if ((${#missing[@]})); then
        die "Missing required tool(s): ${missing[*]}"
    fi
}

# ---------- 4. Usage / help (R11) ----------
usage() {
    cat <<'EOF'
Usage: mesh-wifi-debug.sh [OPTIONS]

Options:
  --label <name>        Label identifying the measurement location (required).
  --out-dir <path>      Directory for .log and .json files (default: ./).
  --detect-role         Enable heuristic detection of mesh node role (root/repeater).
  -h, --help            Show this help message and exit.

How it works:
  1. Pre‑flight: verify required binaries (iw, nmcli, ping, awk, jq, etc.).
  2. Determine the mesh SSID via the active Wi‑Fi connection (nmcli).
  3. Scan the radio environment (iw) and keep only APs broadcasting that SSID.
  4. Record RSSI and Tx‑rate for the associated AP and each neighbouring mesh AP.
  5. Resolve the default gateway and ping it to obtain packet‑loss and latency.
  6. Assemble a JSON report and a human‑readable log file, both named after the label.
  7. Exit codes: 0 = success, 2 = warnings only, 1 = fatal error.

Example:
  ./mesh-wifi-debug.sh --label kitchen --out-dir /tmp/wifi-data --detect-role
EOF
    exit 0
}

# ---------- 5. Argument parsing ----------
while (( "$#" )); do
    case "$1" in
        --label)
            LABEL="${2:-}"
            shift 2
            ;;
        --out-dir)
            OUT_DIR="${2:-}"
            shift 2
            ;;
        --detect-role)
            DETECT_ROLE=true
            shift
            ;;
        -h|--help)
            usage
            ;;
        *)
            die "Unknown option: $1"
            ;;
    esac
done

[[ -z "$LABEL" ]] && die "Missing required --label argument"

# Normalise output directory
mkdir -p "$OUT_DIR" || die "Cannot create output directory $OUT_DIR"

LOGFILE="${OUT_DIR}/${LABEL}.log"
JSONFILE="${OUT_DIR}/${LABEL}.json"

# Reset warning flag
WARNED=false

# ---------- 6. Run pre‑flight checks ----------
check_tools

# ---------- 7. Data collection ----------
# 7.1 Determine interface used for Wi‑Fi
IFACE=$(nmcli -t -f DEVICE,TYPE device status | awk -F: '$2=="wifi"{print $1; exit}')
[[ -z "$IFACE" ]] && die "No Wi‑Fi interface detected"

# 7.2 Current connection details (R7)
CURRENT=$(nmcli -t -f ACTIVE,SSID,BSSID,CHAN,RATE device wifi list \
          | grep "^yes" | head -n1)
IFS=':' read -r _ CUR_SSID CUR_BSSID _ CUR_RATE <<<"$CURRENT"
[[ -z "$CUR_SSID" ]] && die "Unable to determine current SSID"
[[ -z "$CUR_BSSID" ]] && die "Unable to determine current BSSID"

# RSSI from iw dev $IFACE link
LINK_INFO=$(iw dev "$IFACE" link 2>/dev/null || true)
CURRENT_RSSI=$(awk -F': ' '/signal:/ {print $2}' <<<"$LINK_INFO")
[[ -z "$CURRENT_RSSI" ]] && warn "Could not parse RSSI for current AP"

# 7.3 Scan for same‑SSID APs (R7)
SCAN_RAW=$(iw dev "$IFACE" scan 2>/dev/null || true)
# Extract lines of interest; keep only entries matching current SSID
IFS=$'\n' read -d '' -r -a AP_LINES <<<"$SCAN_RAW"

declare -a NEIGHBORS
while read -r line; do
    if [[ $line =~ BSSID\ ([0-9A-Fa-f:]{17}) ]]; then
        BSSID="${BASH_REMATCH[1]}"
        read -r next
        # next line should contain SSID and signal
        if [[ $next =~ SSID\ (.*) ]]; then
            SSID="${BASH_REMATCH[1]}"
        fi
        if [[ $next =~ signal:\ ([-0-9]+) ]]; then
            RSSI="${BASH_REMATCH[1]}"
        fi
        # Find Tx‑rate line somewhere after
        TX_RATE=$(awk -F': ' '/tx bitrate:/ {print $2}' <<<"$line $next")
        # Keep only matching mesh SSID
        if [[ "$SSID" == "$CUR_SSID" && "$BSSID" != "$CUR_BSSID" ]]; then
            NEIGHBORS+=("$BSSID|$RSSI|$TX_RATE")
        fi
    fi
done <<<"$SCAN_RAW"

# 7.4 Default gateway (R8)
GATEWAY=$(ip route show default | awk '/default/ {print $3}')
[[ -z "$GATEWAY" ]] && die "Unable to determine default gateway"

# 7.5 Ping test (R8)
PING_OUT=$(ping -c 5 -q "$GATEWAY" 2>/dev/null || true)
LOSS_PCT=$(awk -F',' '/packet loss/ {gsub(/%/,"",$2); print $2}' <<<"$PING_OUT")
AVG_RTT=$(awk -F'/' '/rtt/ {print $5}' <<<"$PING_OUT")
[[ -z "$LOSS_PCT" ]] && warn "Ping loss parsing failed"
[[ -z "$AVG_RTT" ]] && warn "Ping RTT parsing failed"

# 7.6 Optional role detection (R9)
if $DETECT_ROLE; then
    # Example heuristic: SSID suffix "_root" → root, otherwise repeater
    if [[ "$CUR_SSID" =~ _root$ ]]; then
        ROLE="root"
    else
        ROLE="repeater"
    fi
fi

# ---------- 8. Build JSON ----------
TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

# Helper to build neighbor array
neighbors_json="[]"
if ((${#NEIGHBORS[@]})); then
    neighbors_json=$(printf '%s\n' "${NEIGHBORS[@]}" |
        jq -R -s 'split("\n")[:-1] |
                map(split("|"))
                | map({bssid: .[0],
                       rssi: (.[1]|tonumber),
                       tx_rate_mbps: (.[2]|tonumber)})')
fi

JSON=$(jq -n \
    --arg label "$LABEL" \
    --arg ts "$TIMESTAMP" \
    --arg ssid "$CUR_SSID" \
    --arg bssid "$CUR_BSSID" \
    --argjson rssi "${CURRENT_RSSI:-null}" \
    --argjson rate "${CUR_RATE:-null}" \
    --argjson loss "${LOSS_PCT:-null}" \
    --argjson rtt "${AVG_RTT:-null}" \
    --argjson neighbors "$neighbors_json" \
    --arg gateway "$GATEWAY" \
    $( $DETECT_ROLE && echo "--arg role \"$ROLE\"" || echo ) \
    '
    {
      label: $label,
      timestamp: $ts,
      mesh_ssid: $ssid,
      current_ap: {
        bssid: $bssid,
        rssi: ($rssi|tonumber? // null),
        tx_rate_mbps: ($rate|tonumber? // null)
      },
      available_mesh_aps: $neighbors,
      mesh_role: ($role // null),
      connectivity: {
        gateway: $gateway,
        ping_loss_pct: ($loss|tonumber? // null),
        ping_avg_ms: ($rtt|tonumber? // null)
      }
    }
    ')
echo "$JSON" >"$JSONFILE"

# ---------- 9. Logging ----------
log "INFO" "Label: $LABEL"
log "INFO" "Connected to mesh SSID: $CUR_SSID (BSSID $CUR_BSSID) – RSSI $CURRENT_RSSI dBm"
if ((${#NEIGHBORS[@]})); then
    log "INFO" "Nearby mesh nodes (${#NEIGHBORS[@]}):"
    for n in "${NEIGHBORS[@]}"; do
        IFS='|' read -r nb rssi rate <<<"$n"
        log "INFO" "    • $nb – RSSI $rssi dBm, Tx $rate"
    done
else
    log "WARN" "No other mesh APs detected"
fi
log "INFO" "Ping to gateway $GATEWAY: $LOSS_PCT% loss, avg ${AVG_RTT} ms"
log "INFO" "JSON written to $JSONFILE"

# ---------- 10. Exit status ----------
if $WARNED; then
    exit 2   # warnings only
else
    exit 0
fi
