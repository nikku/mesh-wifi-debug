# How to tune Wi-Fi background scan

## Prerequisites

Ubuntu, `network manager` and `wpa_supplicant`.

## Configuration - `/etc/NetworkManager/conf.d/wifi-bgscan.conf`

```
[device]
wifi.scan-rand-mac-address=no   # keep MAC stable for mesh (optional)

[wifi]
bgscan="simple:30:-60:300"      # 30s short scan, threshold ‑60dBm (≈80%), 5min long scan
```

## Verification

See what background scan is configured (currently connected network):

```
sudo wpa_cli -i $(iw dev | awk '/Interface/ {print $2}') get_network 0 bgscan
```

Enable network manager debug logging:

```
sudo nmcli general logging level DEBUG domains ALL
```

Trace scanning in the logs:

```
sudo journalctl -u NetworkManager -f | grep -i "bgscan\|scan\|roam"
```