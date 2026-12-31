import AppKit
import SwiftUI
import OctetCore

extension Occupancy {
    var tint: Color {
        switch self {
        case .idle: return Color(nsColor: .systemGreen)
        case .busy: return Color(nsColor: .systemRed)
        case .unknown: return Color(nsColor: .systemGray)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let monitor = Monitor()
    private let panel = NSPopover()
    private var status: NSStatusItem!
    private var preferencesWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if let index = CommandLine.arguments.firstIndex(of: "--render-preview"),
           index + 1 < CommandLine.arguments.count {
            renderPreview(to: CommandLine.arguments[index + 1])
            return
        }
        #endif
        installMenus()
        status = NSStatusBar.system.statusItem(withLength: 36)
        status.button?.target = self
        status.button?.action = #selector(toggle)
        status.button?.imagePosition = .imageOnly
        monitor.redraw = { [weak self] in self?.redraw() }
        monitor.settings = { [weak self] in self?.showSettings() }
        panel.behavior = .transient
        panel.delegate = self
        panel.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.contentViewController = NSHostingController(rootView: Panel(monitor: monitor))
        panel.contentSize = Panel.size
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(sleep), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
        redraw()
        monitor.readConfig(restore: true)
    }

    @objc private func sleep() { monitor.stop() }
    @objc private func wake() { monitor.resume() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if let window = preferencesWindow, window.isVisible {
            window.makeKeyAndOrderFront(nil)
        } else if !panel.isShown {
            toggle()
        }
        return false
    }

    private func redraw() {
        let cards = monitor.snapshot?.slots ?? Array<Card?>(repeating: nil, count: 8)
        let icon = NSImage(size: NSSize(width: 28, height: 16), flipped: true) { _ in
            for (index, card) in cards.enumerated() {
                let rect = NSRect(x: 1 + 7 * (index % 4), y: 2 + 7 * (index / 4), width: 5, height: 5)
                let dot = NSBezierPath(ovalIn: rect)
                switch card?.state ?? .unknown {
                case .idle: NSColor(srgbRed: 0.16, green: 0.79, blue: 0.34, alpha: 1).setFill()
                case .busy: NSColor(srgbRed: 1, green: 0.24, blue: 0.21, alpha: 1).setFill()
                case .unknown: NSColor(srgbRed: 0.58, green: 0.58, blue: 0.61, alpha: 1).setFill()
                }
                dot.fill()
                NSColor.black.withAlphaComponent(0.18).setStroke()
                dot.lineWidth = 0.5
                dot.stroke()
            }
            return true
        }
        icon.isTemplate = false
        let title = monitor.target.map { "Octet · \($0)" } ?? "Octet · 选择 SSH 目标"
        let detail = cards.compactMap { $0.map { "\($0.id) \($0.state.rawValue)" } }.joined(separator: "   ")
        let label = detail.isEmpty ? title : title + "\n" + detail
        status.button?.image = icon
        status.button?.toolTip = label
        status.button?.setAccessibilityLabel(label)
    }

    @objc private func toggle() {
        guard let button = status.button else { return }
        if panel.isShown { panel.performClose(nil); return }
        if monitor.choosing { monitor.readConfig() }
        NSApp.activate(ignoringOtherApps: true)
        panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        panel.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        monitor.query = ""
        monitor.choosing = monitor.target == nil
    }

    @objc private func showSettings() {
        panel.performClose(nil)
        if let window = preferencesWindow, window.isVisible {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let content = PreferencesView(monitor: monitor) { [weak self] in self?.preferencesWindow?.close() }
        let window = NSWindow(contentViewController: NSHostingController(rootView: content))
        window.title = "Octet 设置"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("OctetPreferences")
        window.center()
        preferencesWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    // An accessory app still needs the standard Edit menu for text fields and editors.
    private func installMenus() {
        let menu = NSMenu()
        let appMenu = NSMenu()
        let settings = appMenu.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(withTitle: "退出 Octet", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = appMenu
        let edit = NSMenu(title: "编辑")
        for (title, action, key) in [
            ("撤销", "undo:", "z"), ("剪切", "cut:", "x"), ("复制", "copy:", "c"),
            ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")
        ] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = menu
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard monitor.target != nil else { return .terminateNow }
        monitor.stop { DispatchQueue.main.async { sender.reply(toApplicationShouldTerminate: true) } }
        return .terminateLater
    }
}
