# SysWatch desktop panel

`SysWatchWidget.swift` builds a small always-on-top macOS panel. It refreshes
every 10 seconds by running `syswatch snapshot --json` and shows CPU, memory,
disk IOPS, GPU utilisation and the three busiest processes.

Build and install (requires the Xcode command line Swift compiler and an
installed SysWatch binary at `~/.local/bin/syswatch`):

```sh
swiftc -parse-as-library -O macos/SysWatchWidget.swift -framework AppKit -framework SwiftUI \
  -o ~/.local/bin/syswatch-widget
~/.local/bin/syswatch-widget
```

Drag the panel by its background. It stays above normal windows and appears
across Spaces. Quit it from Activity Monitor.
