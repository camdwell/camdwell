#!/usr/bin/env bash

# Copyright (c) 2021-2026 community-scripts ORG
# Author: Stephen Temkin
# License: MIT (this script; Camdwell itself is AGPL-3.0)
# Source: https://github.com/camdwell/camdwell

source /dev/stdin <<<"$FUNCTIONS_FILE_PATH"
color
verb_ip6
catch_errors
setting_up_container
network_check
update_os

msg_info "Installing Dependencies"
$STD apt install -y ffmpeg libargon2-1
msg_ok "Installed Dependencies"

USE_ORIGINAL_FILENAME="true" fetch_and_deploy_gh_release "camdwell" "camdwell/camdwell" "singlefile" "latest" "/opt/camdwell" "camdwell_linux_amd64"

msg_info "Creating Service"
useradd --system --home /var/lib/camdwell --shell /usr/sbin/nologin camdwell
install -d -o camdwell -g camdwell -m 700 /var/lib/camdwell
cat <<EOF2 >/etc/systemd/system/camdwell.service
[Unit]
Description=Camdwell camera server
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=/opt/camdwell/camdwell_linux_amd64 --data /var/lib/camdwell
User=camdwell
Group=camdwell
Restart=on-failure
RestartSec=3
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
ReadWritePaths=/var/lib/camdwell
# Recording to a disk or share mounted into this container? systemctl edit camdwell, then add under [Service]
# ReadWritePaths=-/mnt/recordings  (a share mounted only after Camdwell started needs systemctl restart camdwell)

[Install]
WantedBy=multi-user.target
EOF2
systemctl enable -q --now camdwell
msg_ok "Created Service"

motd_ssh
customize
cleanup_lxc
