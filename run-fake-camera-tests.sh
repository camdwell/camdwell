#!/bin/sh
# Runs the fake-camera compatibility tests.
#
# With Xcode installed, plain `swift test` is enough. With only Apple's command-line tools, SwiftPM does not find
# the swift-testing framework that ships with them, so its location is passed here. Extra arguments go to
# `swift test` (for example: ./run-fake-camera-tests.sh --filter BrandTests).
#
# Plain `swift test` works too once `swift build -c release --product camdwell` has been run.
set -e
cd "$(dirname "$0")"
# The tests of the server as a whole start the real program, built the way it is shipped.
swift build -c release --product camdwell
DEV="$(xcode-select -p 2>/dev/null || true)"
if [ -d "$DEV/Library/Developer/Frameworks/Testing.framework" ] && [ ! -d "$DEV/Platforms" ]; then
    F="$DEV/Library/Developer/Frameworks"
    L="$DEV/Library/Developer/usr/lib"
    exec swift test --enable-swift-testing \
        -Xswiftc -F"$F" -Xswiftc -plugin-path -Xswiftc "$DEV/usr/lib/swift/host/plugins/testing" \
        -Xlinker -F"$F" -Xlinker -rpath -Xlinker "$F" -Xlinker -L"$L" -Xlinker -rpath -Xlinker "$L" "$@"
fi
exec swift test "$@"
