#!/usr/bin/env bash
# Run on a Proxmox VE host:
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/camdwell/camdwell/main/proxmox/ct/camdwell.sh)"
_CS_DEFAULT_URL="https://raw.githubusercontent.com/camdwell/camdwell/main/proxmox"
# Keep the bootstrap and subsequent engine downloads on the same revision.
unset COMMUNITY_SCRIPTS_CORE_DIR COMMUNITY_SCRIPTS_DIR
export COMMUNITY_SCRIPTS_CORE_URL="https://raw.githubusercontent.com/community-scripts/core/7cea42d8a3f7164d1813906f386c6d690eba7fc5"
_cs_boot=$(curl -fsS --max-time 60 "$COMMUNITY_SCRIPTS_CORE_URL/core/build.func") || exit 1
[[ -n "$_cs_boot" ]] || exit 1
source /dev/stdin <<<"$_cs_boot" || exit 1
unset _cs_boot
# Copyright (c) 2021-2026 community-scripts ORG
# Author: Stephen Temkin
# License: MIT (this script; Camdwell itself is AGPL-3.0)
# Source: https://github.com/camdwell/camdwell

APP="Camdwell"
var_tags="${var_tags:-nvr;cameras;video}"
var_cpu="${var_cpu:-2}"
var_ram="${var_ram:-2048}"
var_disk="${var_disk:-8}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-no}"
var_unprivileged="${var_unprivileged:-1}"

# The engine keeps its banners in its own repository, which has none for Camdwell: without this it looks for
# one twice each time the banner is drawn and prints "curl: (22) ... 404". Put ours where it looks first.
_cw_headers="$(declare -f community_scripts_dir >/dev/null 2>&1 && community_scripts_dir || echo /usr/local/community-scripts)/headers/ct"
if [[ ! -s "$_cw_headers/camdwell" ]] && mkdir -p "$_cw_headers" 2>/dev/null; then
  cat >"$_cw_headers/camdwell" 2>/dev/null <<'CAMDWELL_BANNER' || true
   ______                    __              ____
  / ____/___ _____ ___  ____/ /      _____  / / /
 / /   / __ `/ __ `__ \/ __  / | /| / / _ \/ / /
/ /___/ /_/ / / / / / / /_/ /| |/ |/ /  __/ / /
\____/\__,_/_/ /_/ /_/\__,_/ |__/|__/\___/_/_/
CAMDWELL_BANNER
fi

header_info "$APP"
variables
color
catch_errors

function update_script() {
  header_info
  check_container_storage
  check_container_resources
  if [[ ! -f /opt/camdwell/camdwell_linux_amd64 ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi

  if check_for_gh_release "camdwell" "camdwell/camdwell"; then
    apt-get install -y libargon2-1 || exit 1
    msg_info "Stopping service"
    systemctl stop camdwell
    msg_ok "Stopped service"

    USE_ORIGINAL_FILENAME="true" fetch_and_deploy_gh_release "camdwell" "camdwell/camdwell" "singlefile" "latest" "/opt/camdwell" "camdwell_linux_amd64"

    msg_info "Starting service"
    systemctl start camdwell
    msg_ok "Started service"
    msg_ok "Updated successfully!"
  fi
  exit
}

start
build_container
description

msg_ok "Completed successfully!\n"
echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
echo -e "${INFO}${YW}Access it using the following URL:${CL}"
echo -e "${GATEWAY}${BGN}http://${IP}:8719${CL}"
