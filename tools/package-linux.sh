#!/bin/zsh
# Builds the Linux server for release and makes the download: dist/camdwell-<version>-linux-x86_64.tar.gz
# holding the program, the service file and install.sh, plus a .sha256 file beside it.
# The build runs in the Debian 13 build container (CT 103 on the Proxmox host "pve"; CT 101 is the live server), which has Swift installed.
#   tools/package-linux.sh
set -e
cd "$(dirname "$0")/.."
VER=$(grep -o 'Camdwell server [0-9.]*' Sources/camdwell/main.swift | awk '{print $3}')
NAME="camdwell-$VER-linux-x86_64"
CT=103
echo "building $NAME in container $CT"
git archive --format=tar HEAD Package.swift Sources Tests packaging | ssh pve "cat > /tmp/camdwell-src.tar && pct push $CT /tmp/camdwell-src.tar /root/camdwell-src.tar"
ssh pve "pct exec $CT -- bash -c '
  set -e
  . /root/.local/share/swiftly/env.sh
  rm -rf /root/camdwell-build && mkdir -p /root/camdwell-build && cd /root/camdwell-build && tar xf /root/camdwell-src.tar
  swift build -j 2 -c release --static-swift-stdlib --product camdwell 2>&1 | tail -1
  rm -rf /root/$NAME && mkdir /root/$NAME
  cp .build/release/camdwell packaging/camdwell.service packaging/install.sh /root/$NAME/
  strip /root/$NAME/camdwell
  cd /root && tar czf $NAME.tar.gz $NAME && ls -la $NAME.tar.gz
'"
mkdir -p dist
ssh pve "pct pull $CT /root/$NAME.tar.gz /tmp/$NAME.tar.gz && cat /tmp/$NAME.tar.gz" > "dist/$NAME.tar.gz"
# the program on its own as well: the Proxmox community script downloads this single file
tar xzf "dist/$NAME.tar.gz" -C dist "$NAME/camdwell" && mv "dist/$NAME/camdwell" dist/camdwell_linux_amd64 && rmdir "dist/$NAME"
(cd dist && shasum -a 256 "$NAME.tar.gz" camdwell_linux_amd64 > SHA256SUMS && cat SHA256SUMS)
echo "made dist/$NAME.tar.gz ($(du -h dist/$NAME.tar.gz | cut -f1))"
