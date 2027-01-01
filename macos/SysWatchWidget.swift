import AppKit
import SwiftUI

// Each line contains a compact summary and the CLI's styled text runs.
// The Rust child owns sampling and navigation, including while the panel is hidden.
struct DisplayFrame: Decodable {
    struct ProcessRow: Decodable {
        let name: String
        let cpu: Double
    }
    struct Summary: Decodable {
        let cpu, used, total: Double
        let gpu, read, write: Double?
        let top: [ProcessRow]
        let state: String
        let recording: Bool
        let background, columns, rows: Int
    }
    struct Run: Decodable {
        let x, y, fg, bg: Int
        let bold: Bool
        let text: String
    }

    let summary: Summary
    let runs: [Run]

    init(from decoder: Decoder) throws {
        var frame = try decoder.unkeyedContainer()
        summary = try frame.decode(Summary.self)
        runs = try frame.decode([Run].self)
    }
}

@MainActor final class Monitor: ObservableObject {
    @Published var frame: DisplayFrame?
    @Published var failure: String?
    @Published var compact = UserDefaults.standard.bool(forKey: "compact")
    private var process: Process?
    private var input: FileHandle?
    private let writer = DispatchQueue(label: "syswatch.input")

    func start() {
        guard process == nil else { return }
        failure = nil
        frame = nil
        let task = Process()
        let commands = Pipe()
        let output = Pipe()
        task.executableURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin/syswatch")
        task.arguments = ["widget"]
        task.standardInput = commands
        task.standardOutput = output
        do {
            try task.run()
        } catch {
            failure = "Couldn’t start ~/.local/bin/syswatch. \(error.localizedDescription)"
            return
        }
        process = task
        input = commands.fileHandleForWriting
        setVisible(true)
        DispatchQueue.global(qos: .userInitiated).async {
            let stream = output.fileHandleForReading
            var buffer = Data()
            let decoder = JSONDecoder()
            // The dispatch block lasts for the whole session. Drain Foundation's
            // temporary pipe buffers on each read, even for partial frames.
            while autoreleasepool(invoking: { () -> Bool in
                let chunk = stream.availableData
                guard !chunk.isEmpty else { return false }
                buffer.append(chunk)
                while let end = buffer.firstIndex(of: 10) {
                    let frame = try? decoder.decode(DisplayFrame.self, from: buffer[..<end])
                    buffer.removeSubrange(...end)
                    // Only this reader waits. Don't queue old frames if the UI is busy.
                    DispatchQueue.main.sync { [weak self] in
                        guard let self, self.process === task else { return }
                        self.frame = frame
                        self.failure = frame == nil ? "Couldn’t read the SysWatch display." : nil
                    }
                }
                return true
            }) {}
            task.waitUntilExit()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.process === task else { return }
                self.process = nil
                self.input = nil
                if task.terminationStatus == 0 {
                    NSApp.terminate(nil)
                } else {
                    self.failure = "SysWatch stopped. Check that the app and CLI were installed together."
                }
            }
        }
    }

    func send(_ name: String, _ value: Any) {
        guard let input, var data = try? JSONSerialization.data(withJSONObject: [name: value]) else { return }
        data.append(10)
        writer.async { try? input.write(contentsOf: data) }
    }

    func setVisible(_ visible: Bool) {
        send("view", visible ? (compact ? "compact" : "full") : "hidden")
    }

    func stop() {
        // EOF lets the child finish any active recording.
        try? input?.close()
        input = nil
    }
}

private extension NSColor {
    convenience init(rgb: Int) {
        self.init(srgbRed: CGFloat(rgb >> 16 & 255) / 255,
                  green: CGFloat(rgb >> 8 & 255) / 255,
                  blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

final class Grid: NSView {
    var frameData: DisplayFrame? { didSet { needsDisplay = true } }
    var send: ((String, Any) -> Void)?
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let data = frameData else { return }
        let summary = data.summary
        let dx = bounds.width / CGFloat(summary.columns)
        let dy = bounds.height / CGFloat(summary.rows)
        let size = min(dx / 0.6021, dy / 1.18)
        let regular = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        let bold = NSFont.monospacedSystemFont(ofSize: size, weight: .bold)
        NSColor(rgb: summary.background).setFill()
        bounds.fill()
        for run in data.runs {
            let x = CGFloat(run.x) * dx
            let y = CGFloat(run.y) * dy
            if run.bg != summary.background {
                NSColor(rgb: run.bg).setFill()
                NSRect(x: x, y: y, width: dx * CGFloat(run.text.count), height: dy).fill()
            }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: run.bold ? bold : regular, .foregroundColor: NSColor(rgb: run.fg),
                .ligature: 0
            ]
            (run.text as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: attributes)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let summary = frameData?.summary else { return }
        let p = convert(event.locationInWindow, from: nil)
        send?("click", [Int(p.x * CGFloat(summary.columns) / bounds.width),
                        Int(p.y * CGFloat(summary.rows) / bounds.height)])
    }

    private var scroll: CGFloat = 0
    override func scrollWheel(with event: NSEvent) {
        scroll += event.scrollingDeltaY
        if abs(scroll) >= (event.hasPreciseScrollingDeltas ? 18 : 1) {
            send?("scroll", scroll > 0)
            scroll = 0
        }
    }
}

struct Dashboard: NSViewRepresentable {
    let monitor: Monitor
    let data: DisplayFrame

    func makeNSView(context: Context) -> Grid {
        let grid = Grid()
        grid.send = { [weak monitor] in monitor?.send($0, $1) }
        return grid
    }

    func updateNSView(_ grid: Grid, context: Context) {
        grid.frameData = data
    }
}

struct CompactView: View {
    let summary: DisplayFrame.Summary
    private let mint = Color(red: 0.37, green: 0.89, blue: 0.73)

    private func metric(_ name: String, _ value: Double?, _ tint: Color, detail: String? = nil) -> some View {
        VStack(spacing: 6) {
            HStack {
                Text(name).fontWeight(.medium)
                Spacer()
                if let detail { Text(detail).foregroundStyle(.secondary) }
                Text(value.map { String(format: "%.0f%%", $0) } ?? "—").bold()
            }
            ProgressView(value: min(100, max(0, value ?? 0)), total: 100).tint(tint)
        }
    }

    private func iops(_ title: String, _ value: Double?) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value.map { String(format: "%.0f", $0) } ?? "—").bold()
        }
    }

    var body: some View {
        VStack(spacing: 13) {
            metric("CPU", summary.cpu, mint)
            metric("Memory", summary.total > 0 ? 100 * summary.used / summary.total : nil, .cyan,
                   detail: String(format: "%.1f / %.0f GiB", summary.used / 1073741824, summary.total / 1073741824))
            metric("GPU", summary.gpu, .purple)
            Divider()
            HStack(spacing: 20) {
                iops("Read IOPS", summary.read)
                iops("Write IOPS", summary.write)
            }
            Divider()
            VStack(alignment: .leading, spacing: 7) {
                Text("TOP CPU PROCESSES").font(.caption.bold()).foregroundStyle(.secondary).tracking(0.8)
                ForEach(Array(summary.top.enumerated()), id: \.offset) { _, row in
                    HStack {
                        Text(row.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(String(format: "%.1f%%", row.cpu)).foregroundStyle(mint)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .monospacedDigit()
        .padding(18)
    }
}

struct PanelView: View {
    @ObservedObject var monitor: Monitor
    let resize: () -> Void
    let hide: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "waveform.path.ecg").foregroundStyle(.mint)
                Text("SysWatch").font(.system(size: 14, weight: .semibold))
                if let s = monitor.frame?.summary, monitor.failure == nil {
                    HStack(spacing: 5) {
                        Circle().fill(s.state == "Live" ? Color.mint : .orange).frame(width: 6, height: 6)
                        Text(s.state).font(.caption).foregroundStyle(.secondary)
                        if s.recording { Text("REC").font(.caption.bold()).foregroundStyle(.red) }
                    }
                }
                Spacer()
                Button(action: resize) {
                    Label(monitor.compact ? "All metrics" : "Compact",
                          systemImage: monitor.compact ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left")
                }
                .buttonStyle(.bordered)
                Button(action: hide) { Image(systemName: "xmark.circle.fill").font(.title3) }
                    .help("Hide SysWatch")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .frame(height: 42)
            .background(Color(red: 0.105, green: 0.14, blue: 0.19))
            Group {
                if let message = monitor.failure {
                    Text(message).multilineTextAlignment(.center).padding()
                } else if let data = monitor.frame {
                    if monitor.compact {
                        CompactView(summary: data.summary)
                    } else if !data.runs.isEmpty {
                        Dashboard(monitor: monitor, data: data).padding(10)
                            .background(Color(nsColor: NSColor(rgb: data.summary.background)))
                    } else {
                        ProgressView().controlSize(.small)
                    }
                } else {
                    ProgressView("Reading system activity…").controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(red: 0.063, green: 0.082, blue: 0.118))
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(.white.opacity(0.14)))
        .preferredColorScheme(.dark)
    }
}

final class Panel: NSPanel {
    override var canBecomeKey: Bool { true }
    var input: ((String) -> Void)?

    override func sendEvent(_ event: NSEvent) {
        guard event.type == .keyDown, !event.modifierFlags.contains(.command) else {
            super.sendEvent(event)
            return
        }
        let keys: [UInt16: String] = [
            36: "enter", 76: "enter", 48: event.modifierFlags.contains(.shift) ? "backTab" : "tab",
            51: "backspace", 53: "esc", 115: "home", 119: "end", 116: "pageUp", 121: "pageDown",
            123: "left", 124: "right", 125: "down", 126: "up"
        ]
        if let key = keys[event.keyCode] ?? event.characters, !key.isEmpty { input?(key) }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private let monitor = Monitor()
    private let panel = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "SysWatch")
            button.image?.isTemplate = true
            button.toolTip = "Show or hide SysWatch • Right-click to quit"
            button.target = self
            button.action = #selector(clicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        panel.title = "SysWatch"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.input = { [weak self] key in
            guard let self else { return }
            if !self.monitor.compact { self.monitor.send("key", key) }
            else if key == "esc" { self.hide() }
            else if key == "q" { NSApp.terminate(nil) }
        }
        let root = PanelView(monitor: monitor, resize: { [weak self] in
            guard let self else { return }
            self.monitor.compact.toggle()
            UserDefaults.standard.set(self.monitor.compact, forKey: "compact")
            self.show()
        }, hide: { [weak self] in self?.hide() })
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        panel.contentView = host
        show()
    }

    @objc private func clicked() {
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            let menu = NSMenu()
            let toggle = menu.addItem(withTitle: panel.isVisible ? "Hide SysWatch" : "Show SysWatch",
                                      action: #selector(togglePanel), keyEquivalent: "")
            toggle.target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit SysWatch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            item.menu = menu
            item.button?.performClick(nil)
            item.menu = nil
        } else {
            togglePanel()
        }
    }

    @objc private func togglePanel() {
        if panel.isVisible { hide() } else { show() }
    }

    private func hide() {
        panel.orderOut(nil)
        monitor.setVisible(false)
    }

    private func show() {
        let anchor = item.button?.window
        guard let screen = anchor?.screen ?? NSScreen.main else { return }
        let area = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        // Keep the 132 × 44 CLI grid proportional on small laptop displays.
        let scale = min(1, (area.width - 20) / 1033, (area.height - 62) / 682)
        let width = monitor.compact ? 344 : floor(1033 * scale) + 20
        let height = monitor.compact ? 366 : floor(682 * scale) + 62
        let center = anchor?.frame.midX ?? area.maxX
        let x = min(max(area.minX, center - width / 2), area.maxX - width)
        panel.setFrame(NSRect(x: floor(x), y: area.maxY - height, width: width, height: height), display: true)
        panel.makeKeyAndOrderFront(nil)
        monitor.start()
        monitor.setVisible(true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) { monitor.stop() }
}

@MainActor @main struct SysWatchWidgetApp {
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
