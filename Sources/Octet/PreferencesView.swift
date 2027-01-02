import SwiftUI
import OctetCore

@MainActor
struct PreferencesView: View {
    @ObservedObject var monitor: Monitor
    let dismiss: () -> Void
    @State private var draft: Preferences
    @State private var host: String
    @State private var tab = 0
    @State private var customID: String
    @State private var error = ""
    @State private var deleting = false

    init(monitor: Monitor, tab: Int = 0, dismiss: @escaping () -> Void) {
        self.monitor = monitor
        _tab = State(initialValue: tab)
        self.dismiss = dismiss
        _draft = State(initialValue: monitor.preferences)
        _host = State(initialValue: monitor.target ?? monitor.hosts.first?.alias ?? "")
        _customID = State(initialValue: monitor.preferences.probes.first?.id ?? "")
    }

    private var options: Binding<HostOptions> {
        Binding(get: { draft.targets[host] ?? HostOptions() },
                set: { draft.targets[host] = $0 })
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("设置", selection: $tab) {
                Text("服务器").tag(0)
                Text("自定义架构").tag(1)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 245).padding(.vertical, 13)
            Form {
                if tab == 0 { serverForm } else { commandForm }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Text(error).font(.callout).foregroundStyle(.red).lineLimit(2)
                Spacer()
                Button("取消", action: dismiss).keyboardShortcut(.cancelAction)
                Button("保存") {
                    do { try monitor.apply(draft); dismiss() }
                    catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }.padding(.horizontal, 20).frame(height: 56)
        }
        .frame(width: 540, height: 578)
        .onChange(of: monitor.hosts) { hosts in
            if host.isEmpty { host = hosts.first?.alias ?? "" }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .alert("删除这项监测指令？", isPresented: $deleting) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                for key in Array(draft.targets.keys) where draft.targets[key]?.provider == customID {
                    draft.targets[key]?.provider = ""
                }
                draft.probes.removeAll { $0.id == customID }
                customID = draft.probes.first?.id ?? ""
            }
        } message: { Text("使用此指令的服务器将改为自动识别。保存后生效。") }
    }

    @ViewBuilder private var serverForm: some View {
        if host.isEmpty {
            Section { Text("没有可配置的 SSH 目标。请先在 ~/.ssh/config 中添加 Host 别名。") }
        } else {
            Section {
                Picker("SSH 目标", selection: $host) {
                    ForEach(monitor.hosts) { Text($0.alias).tag($0.alias) }
                    if !monitor.hosts.contains(where: { $0.alias == host }) { Text(host).tag(host) }
                }
                Picker("硬件架构", selection: options.provider) {
                    Text("自动识别").tag("")
                    Divider()
                    ForEach(Vendor.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
                    ForEach(draft.probes) { Text($0.name.isEmpty ? "未命名" : $0.name).tag($0.id) }
                }
                if let vendor = Vendor(rawValue: options.wrappedValue.provider) {
                    LabeledContent("监测工具", value: vendor.executable)
                }
            } footer: {
                Text("自动识别依次检查 Ascend、NVIDIA、Kunlunxin 和启用自动检测的自定义架构。")
            }
            Section {
                ScriptEditor(text: options.mapping).id(host).frame(height: 100)
            } header: {
                HStack {
                    Text("物理卡与逻辑设备映射")
                    Spacer()
                    Button("恢复自动映射") { options.wrappedValue.mapping = "" }
                        .buttonStyle(.link).disabled(options.wrappedValue.mapping.isEmpty)
                }
            } footer: {
                Text("留空沿用自动映射。每行填写一张物理卡，例如 0: 0,1 表示把逻辑设备 0 和 1 合并为物理卡 0。未列出的设备保留原映射。")
            }
        }
    }

    @ViewBuilder private var commandForm: some View {
        Section {
            HStack {
                if draft.probes.isEmpty {
                    Text("尚未添加自定义架构").foregroundStyle(.secondary)
                    Spacer()
                } else {
                    Picker("架构", selection: $customID) {
                        ForEach(draft.probes) { Text($0.name.isEmpty ? "未命名" : $0.name).tag($0.id) }
                    }.labelsHidden()
                }
                Button {
                    let item = CustomProbe()
                    draft.probes.append(item)
                    customID = item.id
                } label: { Image(systemName: "plus") }.help("添加架构")
                Button { deleting = true } label: { Image(systemName: "minus") }
                    .disabled(draft.probes.isEmpty).help("删除架构")
            }
            if let i = draft.probes.firstIndex(where: { $0.id == customID }) {
                TextField("架构名称", text: $draft.probes[i].name, prompt: Text("例如 AMD"))
                TextField("自动检测程序", text: $draft.probes[i].executable, prompt: Text("选填，例如 rocm-smi"))
                VStack(alignment: .leading, spacing: 6) {
                    Text("监测指令").font(.callout)
                    ScriptEditor(text: $draft.probes[i].command).id(customID).frame(height: 83)
                }
            }
        } footer: {
            Text("每 5 秒尝试通过远端 sh 采集，上一轮未结束时跳过。只使用可信的只读指令，不要写入密钥。自动检测程序留空时，需在「服务器」中指定此架构。")
        }
        Section("标准输出格式") {
            VStack(alignment: .leading, spacing: 4) {
                Text("D|物理卡号|逻辑设备号|型号|已用 MiB|总 MiB|利用率 %")
                Text("P|逻辑设备号|PID|进程名|已用 MiB")
                Text("D|0|0|MI300X|4096|196608|35\nP|0|1234|python|4096").foregroundStyle(.secondary)
            }.font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
        }
    }
}

private struct ScriptEditor: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let editor = scroll.documentView as? NSTextView else { return scroll }
        editor.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        editor.isRichText = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.textContainerInset = NSSize(width: 5, height: 5)
        editor.delegate = context.coordinator
        editor.string = text
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.text = $text
        if let editor = view.documentView as? NSTextView, editor.string != text { editor.string = text }
    }

    class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        func textDidChange(_ notification: Notification) {
            if let view = notification.object as? NSTextView { text.wrappedValue = view.string }
        }
    }
}
