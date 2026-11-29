#!/bin/zsh
# Builds the Linux server for release and makes the download: dist/camdwell-<version>-linux-x86_64.tar.gz
# holding the program, the service file and install.sh, plus a .sha256 file beside it.
# The build runs in the Debian 13 build container (CT 101 on the Proxmox host "pve"), which has Swift installed.
#   tools/package-linux.sh
set -e
cd "$(dirname "$0")/.."
VER=$(grep -o 'Camdwell server [0-9.]*' Sources/camdwell/main.swift | awk '{print $3}')
NAME="camdwell-$VER-linux-x86_64"
CT=101
echo "building $NAME in container $CT"
git archive --format=tar HEAD Package.swift Sources Tests packaging | ssh pve "cat > /tmp/camdwell-src.tar && pct push $CT /tmp/camdwell-src.tar /root/camdwell-src.tar"
ssh pve "pct exec $CT -- bash -c '
  set -e
  . /root/.local/share/swiftly/env.sh
  rm -rf /root/camdwell-build && mkdir -p /root/camdwell-build && cd /root/camdwell-build && tar xf /root/camdwell-src.tar
  swift build -c release --static-swift-stdlib --product camdwell 2>&1 | tail -1
  rm -rf /root/$NAME && mkdir /root/$NAME
  cp .build/release/camdwell packaging/camdwell.service packaging/install.sh /root/$NAME/
  strip /root/$NAME/camdwell
  cd /root && tar czf $NAME.tar.gz $NAME && ls -la $NAME.tar.gz
'"
mkdir -p dist
ssh pve "pct pull $CT /root/$NAME.tar.gz /tmp/$NAME.tar.gz && cat /tmp/$NAME.tar.gz" > "dist/$NAME.tar.gz"
(cd dist && shasum -a 256 "$NAME.tar.gz" > "$NAME.tar.gz.sha256" && cat "$NAME.tar.gz.sha256")
echo "made dist/$NAME.tar.gz ($(du -h dist/$NAME.tar.gz | cut -f1))"
