import SwiftUI
import OctetCore

struct Panel: View {
    static let size = CGSize(width: 408, height: 508)
    @ObservedObject var monitor: Monitor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var solid
    @State private var retryFeedback = false

    private var refreshing: Bool { monitor.loading || (monitor.problem != nil && retryFeedback) }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            Group {
                if monitor.choosing {
                    HostPicker(monitor: monitor)
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                } else if let snapshot = monitor.snapshot {
                    Dashboard(sample: snapshot, history: monitor.history)
                        .id(monitor.target)
                        .transition(.opacity)
                } else {
                    connectionState
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            Divider()
            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background {
            if solid { Color(nsColor: .windowBackgroundColor) }
            else { PopoverMaterial() }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: monitor.choosing)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: monitor.snapshot != nil)
        .task(id: retryFeedback) {
            // Keep a manual retry visible even if SSH fails immediately.
            guard retryFeedback else { return }
            try? await Task.sleep(for: .milliseconds(450))
            retryFeedback = false
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            if monitor.choosing {
                if monitor.target != nil {
                    Button { monitor.choosing = false } label: {
                        Image(systemName: "chevron.left").frame(width: 18, height: 22)
                    }.buttonStyle(.plain).help("返回监控")
                    Text("切换服务器").fontWeight(.semibold)
                } else {
                    Image(systemName: "server.rack").foregroundStyle(Color.accentColor)
                    Text("Octet").font(.system(size: 15, weight: .semibold))
                }
            } else {
                Button { monitor.choose() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "server.rack").foregroundStyle(Color.accentColor)
                        Text(monitor.target ?? "").font(.system(size: 14, weight: .semibold))
                            .lineLimit(1).truncationMode(.middle)
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .frame(height: 28).contentShape(Rectangle())
                }.buttonStyle(.plain).help("切换 SSH 目标")
            }
            Spacer()
            Button {
                if monitor.choosing { monitor.readConfig() } else { refresh() }
            } label: {
                Image(systemName: "arrow.clockwise").frame(width: 23, height: 24)
            }
            .disabled(!monitor.choosing && refreshing)
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .keyboardShortcut("r")
            .help(monitor.choosing ? "重新载入 SSH 配置" : "立即刷新")
        }
        .font(.system(size: 14))
        .padding(.horizontal, 17).frame(height: 47)
    }

    private var footer: some View {
        HStack(spacing: 7) {
            if monitor.choosing {
                Image(systemName: "doc.text")
                Text(verbatim: "~/.ssh/config")
                Text("·")
                Text("\(monitor.hosts.count) 个目标")
            } else if let date = monitor.lastAttempt {
                let failed = monitor.problem != nil
                Image(systemName: failed ? "arrow.triangle.2.circlepath" : "clock")
                Text("\(failed ? "上次失败" : "更新于") \(date.formatted(date: .omitted, time: .standard))")
                    .monospacedDigit()
                Text("·")
                if failed {
                    Text(refreshing ? "正在重试…" : "等待重试")
                } else if monitor.loading {
                    Text("正在采集…")
                } else if let duration = monitor.lastDuration {
                    if duration < 0.1 {
                        Text("耗时不足 0.1 秒")
                    } else {
                        Text("耗时 \(duration, format: .number.precision(.fractionLength(1))) 秒")
                            .monospacedDigit()
                    }
                }
            } else {
                Image(systemName: "arrow.triangle.2.circlepath")
                Text("正在获取设备状态")
            }
            Spacer()
            Menu {
                Button("设置…") { monitor.settings() }.keyboardShortcut(",")
                if monitor.target != nil {
                    Button("断开连接") { monitor.disconnect() }
                }
                Divider()
                Button("退出 Octet") { NSApp.terminate(nil) }.keyboardShortcut("q")
            } label: {
                Image(systemName: "gearshape").font(.system(size: 14)).frame(width: 22, height: 24)
            }
            .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
            .help("设置与退出").accessibilityLabel("设置与退出")
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 17)
        .frame(height: 39)
    }

    private func refresh() {
        if monitor.problem != nil { retryFeedback = true }
        monitor.refresh()
    }

    private var connectionState: some View {
        VStack(spacing: 11) {
            if let message = monitor.problem {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 28)).foregroundStyle(.secondary)
                Text("暂时无法获取状态").font(.headline)
                Text(message).font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).textSelection(.enabled).lineLimit(9)
                HStack {
                    Button("监测设置…") { monitor.settings() }
                    RetryButton(loading: refreshing, action: refresh)
                }.padding(.top, 4)
            } else {
                ProgressView().controlSize(.small)
                Text("正在连接并读取设备状态…").foregroundStyle(.secondary)
            }
        }.padding(24)
    }
}

private struct RetryButton: View {
    let loading: Bool
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.clockwise")
                    .rotationEffect(.degrees(hovered && !reduceMotion ? 45 : 0))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovered)
                Text("重试")
            }
            .frame(minWidth: 64)
            .opacity(loading ? 0 : 1)
        }
        .buttonStyle(.borderedProminent)
        .disabled(loading)
        .overlay {
            if loading {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text("重试中")
                }
                .accessibilityHidden(true)
            }
        }
        .onHover { hovered = $0 }
        .accessibilityLabel(loading ? "正在重试" : "重试")
    }
}

private struct PopoverMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

private struct HostPicker: View {
    @ObservedObject var monitor: Monitor
    @FocusState private var focused: Bool
    @State private var selection: String?

    var body: some View {
        let hosts = monitor.filtered
        VStack(spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索 SSH 别名、主机名或用户", text: $monitor.query)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit {
                        if let host = hosts.first(where: { $0.alias == selection }) ?? hosts.first {
                            monitor.connect(host.alias)
                        }
                    }
                if !monitor.query.isEmpty {
                    Button { monitor.query = ""; focused = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(.plain).help("清除搜索")
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 31)
            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.08)))
            .padding(.horizontal, 13).padding(.top, 12)
            if hosts.isEmpty {
                Spacer()
                Image(systemName: monitor.configError == nil ? "magnifyingglass" : "doc.badge.gearshape")
                    .font(.system(size: 26)).foregroundStyle(.secondary)
                Text(monitor.configError ?? "没有匹配的 SSH 目标")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(10)
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(hosts) { host in
                                Button { monitor.connect(host.alias) } label: {
                                    HStack(spacing: 9) {
                                        Image(systemName: "server.rack")
                                            .foregroundStyle(host.alias == monitor.target ? Color.accentColor : .secondary)
                                        Text(host.alias).fontWeight(.medium).lineLimit(1)
                                            .truncationMode(.middle).layoutPriority(1)
                                        Spacer(minLength: 5)
                                        if host.destination != host.alias {
                                            Text(host.destination).font(.caption)
                                                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                        }
                                        if host.alias == monitor.target {
                                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                        }
                                    }
                                    .padding(.horizontal, 9).frame(height: 34)
                                    .background(selection == host.alias ? Color.primary.opacity(0.075) : .clear,
                                                in: RoundedRectangle(cornerRadius: 7))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).id(host.alias)
                                .onHover { over in if over { selection = host.alias } }
                                .help(host.destination)
                            }
                        }.padding(.horizontal, 9).padding(.vertical, 2)
                    }
                    .onMoveCommand { direction in
                        guard direction == .down || direction == .up else { return }
                        let index = hosts.firstIndex { $0.alias == selection } ?? -1
                        let next = direction == .down ? min(index + 1, hosts.count - 1) : max(0, index - 1)
                        selection = hosts[next].alias
                        proxy.scrollTo(hosts[next].alias)
                    }
                    .onChange(of: monitor.query) { _ in
                        selection = nil
                        if let first = monitor.filtered.first { proxy.scrollTo(first.alias, anchor: .top) }
                    }
                }
            }
        }
        .onAppear { focused = true }
        .onExitCommand {
            if !monitor.query.isEmpty { monitor.query = "" }
            else if monitor.target != nil { monitor.choosing = false }
            else { NSApp.keyWindow?.performClose(nil) }
        }
    }
}
