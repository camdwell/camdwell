#!/bin/sh
# Installs the Camdwell camera server from the program file beside this script (or given as the first argument):
# a service account of its own, a folder for its files, and a system service that starts at boot.
set -e
BIN="${1:-$(dirname "$0")/camdwell}"
[ -f "$BIN" ] || { echo "camdwell not found beside this script"; exit 1; }
[ "$(id -u)" = 0 ] || { echo "Run this as root (sudo sh install.sh)"; exit 1; }
# FFmpeg lets Camdwell notice movement. Everything else works without it.
if ! command -v ffmpeg >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1; then
  echo "Installing FFmpeg (used to notice movement)..."
  apt-get install -y -qq ffmpeg >/dev/null 2>&1 || echo "FFmpeg could not be installed. Camdwell will run, but will not notice movement until you install it."
fi
# libcurl is what Camdwell fetches files with (its recognition files, for one); most systems already have it
if ! ldconfig -p 2>/dev/null | grep -q 'libcurl\.so\.4' && command -v apt-get >/dev/null 2>&1; then
  apt-get install -y -qq libcurl4t64 >/dev/null 2>&1 || apt-get install -y -qq libcurl4 >/dev/null 2>&1 || echo "libcurl could not be installed: install libcurl4 and run this again."
fi
# Argon2id is required for password storage. Refuse to install a server build that cannot use it.
if ! ldconfig -p 2>/dev/null | grep -q 'libargon2\.so\.1'; then
  command -v apt-get >/dev/null 2>&1 || { echo "Install libargon2 runtime (libargon2-1) before continuing." >&2; exit 1; }
  apt-get install -y -qq libargon2-1 || { echo "Could not install required libargon2-1." >&2; exit 1; }
fi
id camdwell >/dev/null 2>&1 || useradd --system --home /var/lib/camdwell --shell /usr/sbin/nologin camdwell
install -d -o camdwell -g camdwell -m 700 /var/lib/camdwell
install -m 755 "$BIN" /usr/local/bin/camdwell
install -m 644 "$(dirname "$0")/camdwell.service" /etc/systemd/system/camdwell.service
systemctl daemon-reload
# enable for boot, and restart: when this upgrades a running server, the new program must take over now
systemctl enable camdwell.service
systemctl restart camdwell.service
sleep 1
systemctl --no-pager --lines=0 status camdwell.service | head -4
ADDR=$(hostname -I 2>/dev/null | awk '{print $1}')
echo ""
echo "Camdwell is running. Open  http://${ADDR:-this-machine}:8719  in a browser and choose a password."
echo "For remote access, put Camdwell behind a TLS proxy and enable CAMDWELL_REQUIRE_HTTPS in the service override."
