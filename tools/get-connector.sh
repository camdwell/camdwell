#!/bin/zsh
# Fetches Cloudflare's connector for the Mac App Store's copy of Camdwell (App/MacAppStore/vendor, not in the repository).
# One version, by its checksum, and only if Cloudflare signed it. To move to a newer one: change the three values, and
# write App/MacAppStore/Connector-Licences.txt again (tools/connector-licences.py).
set -e
VERSION=2026.12.2
SUM=9a01239dc2fbdb1af4b7ea7230db612069ae2e6a2ca4466ee70e18b04b7156e3
TEAM=68WVV388M8
cd "$(dirname "$0")/../App/MacAppStore"
mkdir -p vendor
if [ -f vendor/version ] && [ "$(cat vendor/version)" = "$VERSION" ] && [ -x vendor/cloudflared ]; then echo "connector $VERSION is here"; exit 0; fi
W=$(mktemp -d)
curl -fsSL -o "$W/c.tgz" "https://github.com/cloudflare/cloudflared/releases/download/$VERSION/cloudflared-darwin-arm64.tgz"
[ "$(shasum -a 256 "$W/c.tgz" | cut -d' ' -f1)" = "$SUM" ] || { echo "ERROR: the download is not the one expected"; exit 1; }
tar -xzf "$W/c.tgz" -C "$W" cloudflared
codesign --verify --strict -R="anchor apple generic and certificate leaf[subject.OU] = \"$TEAM\"" "$W/cloudflared" || { echo "ERROR: not signed by Cloudflare"; exit 1; }
mv "$W/cloudflared" vendor/cloudflared
echo "$VERSION" > vendor/version
rm -rf "$W"
echo "connector $VERSION fetched"
