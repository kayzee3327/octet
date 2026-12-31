#if DEBUG
import AppKit
import SwiftUI
import OctetCore

/// Offline render check for both appearances. Never opens a connection.
@MainActor
func renderPreview(to directory: String) {
    do {
        let output = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let monitor = Monitor()
        let probe = CustomProbe(name: "Kunlunxin", command: "echo")
        var reader = Probe(options: HostOptions(), custom: [probe])
        var lines = ["__OCTET_PROVIDER__" + probe.id]
        for (id, usage) in [78, 82, 0, 0, 46, 0, 0, 0].enumerated() {
            let memory = usage * 941
            lines.append("D|\(id)|\(id)|P800 OAM|\(memory)|98304|\(usage)")
            if usage != 0 { lines.append("P|\(id)|\(2392 + id)|python|\(memory)") }
        }
        let sample = try reader.parse(lines.joined(separator: "\n"))
        monitor.preview(sample)

        @MainActor func capture<Content: View>(_ content: Content, _ name: String, mode: NSAppearance.Name = .aqua) throws {
            NSApp.appearance = NSAppearance(named: mode)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: Panel.size), styleMask: [.borderless],
                                  backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: mode)
            window.isReleasedWhenClosed = false
            let view = NSHostingView(rootView: content)
            window.setContentSize(view.fittingSize)
            window.contentView = view
            window.layoutIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            let bounds = view.bounds
            guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else {
                throw OctetError("无法生成预览。")
            }
            view.cacheDisplay(in: bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name + ".png"))
            window.close()
        }
        try capture(Panel(monitor: monitor), "light")
        try capture(Panel(monitor: monitor), "dark", mode: .darkAqua)
        let iconRow = HStack(spacing: 12) {
            Image(nsImage: StatusIcon.image(for: Array(repeating: .unknown, count: 8)))
            Image(nsImage: StatusIcon.image(for: Array(repeating: .idle, count: 8)))
            Image(nsImage: StatusIcon.image(for: [.busy, .idle, .idle, .unknown, .busy, .busy, .idle, .idle]))
            Image(systemName: "battery.75")
            Image(systemName: "wifi")
        }.font(.system(size: 13, weight: .medium)).padding(.horizontal, 12).frame(height: 26)
        try capture(VStack(spacing: 0) {
            iconRow.foregroundStyle(.black).background(Color(white: 0.94)).environment(\.colorScheme, .light)
            iconRow.foregroundStyle(.white).background(Color(white: 0.14)).environment(\.colorScheme, .dark)
        }, "status")
        try capture(Dashboard(sample: sample, history: monitor.history, expanded: 0)
            .frame(width: Panel.size.width, height: 420).background(Color(nsColor: .windowBackgroundColor)), "details")
        try capture(PreferencesView(monitor: monitor) {}, "settings")
        try capture(PreferencesView(monitor: monitor, tab: 1) {}, "custom")
        monitor.previewFailure(loading: false)
        try capture(Panel(monitor: monitor), "retry")
        monitor.previewFailure(loading: true)
        try capture(Panel(monitor: monitor), "retrying")
        try capture(Panel(monitor: monitor), "retrying-dark", mode: .darkAqua)
        monitor.choosing = true
        try capture(Panel(monitor: monitor), "picker")
        exit(0)
    } catch {
        print(error)
        exit(1)
    }
}
#endif
