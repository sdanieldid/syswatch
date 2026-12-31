#!/bin/sh
# Install the two release binaries built from the same checkout.
set -eu
case "$*" in
    ""|--start-at-login) ;;
    *) echo "Usage: sh macos/install.sh [--start-at-login]" >&2; exit 2 ;;
esac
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

if [ "${1:-}" = "--start-at-login" ]; then
    agents="$HOME/Library/LaunchAgents"
    label=com.github.sdanieldid.syswatch.login
    mkdir -p "$agents"
    # launchd needs an absolute path. Use plutil to escape the user's home path.
    temp=$(mktemp "$agents/.$label.XXXXXX")
    trap 'rm -f "$temp"' EXIT
    plutil -replace ProgramArguments.2 -string "$app" -o "$temp" "macos/$label.plist"
    mv -f "$temp" "$agents/$label.plist"
    trap - EXIT
    echo "SysWatch will open automatically at your next login."
fi
