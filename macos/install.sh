#!/bin/sh
# Install the two release binaries built from the same checkout.
set -eu
cd "$(dirname "$0")/.."
app="$HOME/Applications/SysWatch.app"
bin="$HOME/.local/bin"
if [ ! -x target/release/syswatch ] || [ ! -x target/release/syswatch-widget ]; then
    echo "Build the CLI and menu bar app first. See macos/README.md." >&2
    exit 1
fi
mkdir -p "$bin" "$app/Contents/MacOS"
install -m 644 macos/Info.plist "$app/Contents/Info.plist"
install -m 755 target/release/syswatch-widget "$app/Contents/MacOS/syswatch-widget"
codesign --force --sign - "$app"
install -m 755 target/release/syswatch "$bin/syswatch"
install -m 755 macos/launch.sh "$bin/syswatch-widget"
