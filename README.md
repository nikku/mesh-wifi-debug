# `mesh-wifi-debug.sh` - Mesh‑Aware Wi‑Fi Debugger  

A Bash utility to debug Wi-Fi mesh‑networks by collecting statistics (SSID, BSSID, RSSI, Tx‑rate, nearby mesh nodes) and connectivity metrics.  

## Usage

```sh
Usage: mesh-wifi-debug.sh [OPTIONS]

Options:
  --label <name>        Label identifying the measurement location (required).
  --out-dir <path>      Directory for .log and .json files (default: ./).
  --detect-role         Enable heuristic detection of mesh node role (root/repeater).
  -h, --help            Show this help message and exit.

Example:
  ./mesh-wifi-debug.sh --label kitchen --out-dir /tmp/wifi-data --detect-role
```

## Output (JSON)

Generates a machine readable record: 

```json
{
  "label": "kitchen",
  "timestamp": "2026-06-27T14:45:03Z",
  "mesh_ssid": "Fritz!Box_1234",
  "current_ap": {
    "bssid": "AA:BB:CC:DD:EE:FF",
    "rssi": -61,
    "tx_rate_mbps": 150.0
  },
  "available_mesh_aps": [
    {"bssid":"11:22:33:44:55:66","rssi":-58,"tx_rate_mbps":152.0},
    {"bssid":"22:33:44:55:66:77","rssi":-73,"tx_rate_mbps":138.0}
  ],
  "mesh_role": "repeater",
  "connectivity": {
    "gateway": "192.168.178.1",
    "ping_loss_pct": 0,
    "ping_avg_ms": 3.9
  }
}
```

## How it works

  1. Pre‑flight: verify required binaries (iw, nmcli, ping, awk, jq, etc.).
  2. Determine the mesh SSID via the active Wi‑Fi connection (nmcli).
  3. Scan the radio environment (iw) and keep only APs broadcasting that SSID.
  4. Record RSSI and Tx‑rate for the associated AP and each neighbouring mesh AP.
  5. Resolve the default gateway and ping it to obtain packet‑loss and latency.
  6. Assemble a JSON report and a human‑readable log file, both named after the label.
  7. Exit codes: 0 = success, 2 = warnings only, 1 = fatal error.

```

