import AppKit
import SwiftUI

struct Snapshot: Decodable {
    struct CPU: Decodable { let usage_pct: Double }
    struct Memory: Decodable { let used_bytes: UInt64; let total_bytes: UInt64 }
    struct DiskIO: Decodable { let read_iops: Double?; let write_iops: Double? }
    struct Proc: Decodable { let name: String; let cpu_pct: Double; let mem_rss: UInt64 }
    struct GPU: Decodable { let name: String; let util_pct: Double? }
    let cpu: CPU
    let mem: Memory
    let disk_io: DiskIO
    let procs: [Proc]
    let gpus: [GPU]
}

@MainActor final class Monitor: ObservableObject {
    @Published var snapshot: Snapshot?
    @Published var errorMessage: String?
    private let executable = "/Users/daniel/.local/bin/syswatch"
    init() { refresh(); Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in Task { @MainActor in self?.refresh() } } }
    func refresh() {
        let task = Process(); task.executableURL = URL(fileURLWithPath: executable); task.arguments = ["snapshot", "--json"]
        let pipe = Pipe(); task.standardOutput = pipe; task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard task.terminationStatus == 0 else { errorMessage = "syswatch snapshot failed (\(task.terminationStatus))"; return }
            snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }
}

struct WidgetView: View {
    @ObservedObject var monitor: Monitor
    private func bytes(_ value: UInt64) -> String { ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .memory) }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Text("SYSWATCH").font(.system(size: 11, weight: .bold, design: .rounded)).tracking(1.5); Spacer(); Circle().fill(.green).frame(width: 7, height: 7) }
            if let s = monitor.snapshot {
                metric("CPU", String(format: "%.0f%%", s.cpu.usage_pct), s.cpu.usage_pct / 100)
                metric("MEMORY", "\(bytes(s.mem.used_bytes)) / \(bytes(s.mem.total_bytes))", Double(s.mem.used_bytes) / max(1, Double(s.mem.total_bytes)))
                HStack(spacing: 0) { small("READ IOPS", String(format: "%.0f", s.disk_io.read_iops ?? 0)); Spacer(); small("WRITE IOPS", String(format: "%.0f", s.disk_io.write_iops ?? 0)) }
                Divider().overlay(.white.opacity(0.1))
                ForEach(Array(s.procs.prefix(3).enumerated()), id: \.offset) { _, p in HStack { Text(p.name).lineLimit(1); Spacer(); Text(String(format: "%.1f%%", p.cpu_pct)).foregroundStyle(.secondary) }.font(.system(size: 11, design: .monospaced)) }
                if let gpu = s.gpus.first { HStack { Text(gpu.name).lineLimit(1); Spacer(); Text(gpu.util_pct.map { String(format: "%.0f%%", $0) } ?? "—") }.font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary) }
            } else { Text(monitor.errorMessage ?? "Waiting for SysWatch…").foregroundStyle(.secondary).lineLimit(3) }
        }.padding(16).frame(width: 270).background(Color(red: 0.08, green: 0.10, blue: 0.13)).foregroundStyle(.white)
    }
    private func small(_ title: String, _ value: String) -> some View { VStack(alignment: .leading, spacing: 4) { Text(title).font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary); Text(value).font(.system(size: 13, weight: .semibold, design: .monospaced)) } }
    private func metric(_ title: String, _ value: String, _ fraction: Double) -> some View { VStack(alignment: .leading, spacing: 5) { HStack { small(title, value); Spacer() }; ProgressView(value: min(1, max(0, fraction))).tint(.cyan) } }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    let monitor = Monitor()
    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 270), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: WidgetView(monitor: monitor)); window.isOpaque = false; window.backgroundColor = .clear
        window.level = .floating; window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; window.hasShadow = true; window.isMovableByWindowBackground = true
        window.setFrameTopLeftPoint(NSPoint(x: NSScreen.main!.visibleFrame.maxX - 24, y: NSScreen.main!.visibleFrame.maxY - 24)); window.orderFrontRegardless(); NSApp.setActivationPolicy(.accessory)
    }
}

@MainActor @main struct SysWatchWidgetApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
