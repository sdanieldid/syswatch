# SysWatch for the macOS menu bar

Click the waveform icon in the menu bar to show or hide the floating panel.
The **×** button also hides it. Right-click the waveform and choose **Quit
SysWatch** to stop the app and its collector. Open **SysWatch** in your
Applications folder or run `syswatch-widget` to bring it back.

- **All metrics** displays the CLI dashboard with all eleven tabs. Click
  a tab or use `1`–`9`, `0` and `-`. **Disks** includes read and write IOPS.
  **Procs** supports sorting with `s`, filtering with `/` and drill-down
  with Return. Press `?` for help or `V` to cycle through the CLI views.
- **Compact** shows CPU, memory, GPU, read and write IOPS, and the top
  three processes by CPU. A dash means the measurement is unavailable.
  The app remembers your panel size.

Both sizes use one running SysWatch collector. Hiding the window stops drawing
while the timeline and any active recording continue. The refresh interval
comes from SysWatch settings and defaults to one second. As in the CLI,
the hardware and OS determine which metrics are available.

## Build and install

Use macOS 13 or later, Rust 1.89 or later, and the Xcode Command Line Tools.
Quit any running copy before updating. Run these commands from the repository root.

```sh
cargo build --release --locked
swiftc -parse-as-library -O macos/SysWatchWidget.swift -framework AppKit -framework SwiftUI \
  -o target/release/syswatch-widget
sh macos/install.sh
~/.local/bin/syswatch-widget
```

The installer places a locally signed app in `~/Applications/SysWatch.app`
and installs `syswatch` and its launcher `syswatch-widget` in `~/.local/bin`.
Build both binaries from the same revision. The app uses this fork's private
`syswatch widget` command to receive the dashboard and send input over pipes.

## Open at login

Use `sh macos/install.sh --start-at-login` in the build steps above to open
SysWatch automatically each time you sign in. The installer writes a LaunchAgent
for your account. It takes effect at your next login. Run `syswatch-widget`
to open the app immediately. Quitting the app keeps it closed until you open
it again or sign back in.

To stop automatic startup, move
`~/Library/LaunchAgents/com.github.sdanieldid.syswatch.login.plist` to the Trash.
Running the installer without the flag preserves your current login preference.
