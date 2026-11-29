#!/bin/sh
# Installs the Homestead camera server from the program file beside this script (or given as the first argument):
# a service account of its own, a folder for its files, and a system service that starts at boot.
set -e
BIN="${1:-$(dirname "$0")/homestead-server}"
[ -f "$BIN" ] || { echo "homestead-server not found beside this script"; exit 1; }
[ "$(id -u)" = 0 ] || { echo "Run this as root (sudo sh install.sh)"; exit 1; }
id homestead >/dev/null 2>&1 || useradd --system --home /var/lib/homestead --shell /usr/sbin/nologin homestead
install -d -o homestead -g homestead -m 700 /var/lib/homestead
install -m 755 "$BIN" /usr/local/bin/homestead-server
install -m 644 "$(dirname "$0")/homestead.service" /etc/systemd/system/homestead.service
systemctl daemon-reload
systemctl enable --now homestead.service
sleep 1
systemctl --no-pager --lines=0 status homestead.service | head -4
ADDR=$(hostname -I 2>/dev/null | awk '{print $1}')
echo ""
echo "Homestead is running. Open  http://${ADDR:-this-machine}:8719  in a browser and choose a password."
