import SwiftUI
import OctetCore

private func memory(_ value: Int?, units: Bool = false) -> String {
    guard let value else { return "—" }
    if value > 0 && value < 1024 { return "\(value) MiB" }
    let gib = (Double(value) / 1024).formatted(.number.precision(.fractionLength(0...1)))
    return gib + (units ? " GiB" : "")
}

struct Dashboard: View {
    let sample: Snapshot
    let history: [Int: [Int]]
    @State private var expanded: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(sample: Snapshot, history: [Int: [Int]], expanded: Int? = nil) {
        self.sample = sample
        self.history = history
        _expanded = State(initialValue: expanded)
    }

    private var model: String {
        let names = Set(sample.cards.map(\.model).filter { !$0.isEmpty })
        return names.count > 1 ? "\(names.count) 种设备型号" : names.first ?? sample.architecture
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model).font(.system(size: 16, weight: .semibold))
                        .lineLimit(1).truncationMode(.tail).help(model)
                    let logical = sample.cards.reduce(0) { $0 + $1.devices.count }
                    Text("\(sample.architecture) · \(sample.cards.count) 张物理卡" +
                         (logical > sample.cards.count ? " · \(logical) 个逻辑设备" : ""))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                Spacer(minLength: 0)
                ForEach([Occupancy.idle, .busy, .unknown], id: \.self) { state in
                    let count = sample.cards.filter { $0.state == state }.count
                    if count > 0 || state != .unknown {
                        HStack(spacing: 4) {
                            Circle().fill(state.tint).frame(width: 7, height: 7)
                            Text("\(count) \(state.rawValue)").font(.system(size: 11.5, weight: .medium))
                                .monospacedDigit()
                        }.fixedSize()
                    }
                }
            }
            .padding(.horizontal, 18).frame(height: 66)
            HStack(spacing: 0) {
                Text("卡号").frame(width: 56, alignment: .leading)
                Text("显存").frame(width: 133, alignment: .leading)
                Text("计算利用率").frame(width: 105, alignment: .leading)
                Spacer()
                Text("进程").padding(.trailing, 22)
            }
            .foregroundStyle(.secondary).font(.system(size: 11))
            .padding(.horizontal, 18).frame(height: 23)
            ScrollViewReader { scroller in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(sample.cards) { card in
                            let open = expanded == card.id
                            VStack(spacing: 0) {
                                CardRow(card: card, history: history[card.id] ?? [], expanded: open) {
                                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                                        expanded = open ? nil : card.id
                                    }
                                }
                                if open {
                                    CardDetails(card: card)
                                        .transition(.opacity.combined(with: .move(edge: .top)))
                                }
                            }
                            .background(open ? Color.primary.opacity(0.045) : .clear, in: RoundedRectangle(cornerRadius: 9))
                            .id(card.id)
                        }
                        if sample.cards.count > 8 {
                            Text("菜单栏显示前 8 张物理卡").font(.caption)
                                .foregroundStyle(.secondary).padding(8)
                        }
                    }.padding(.horizontal, 8)
                }
                .onChange(of: expanded) { id in
                    guard let id else { return }
                    DispatchQueue.main.async {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                            scroller.scrollTo(id, anchor: .top)
                        }
                    }
                }
            }
        }
    }
}

private struct CardRow: View {
    let card: Card
    let history: [Int]
    let expanded: Bool
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var fraction: CGFloat {
        guard let used = card.used, let total = card.total, total > 0 else { return 0 }
        return min(1, CGFloat(used) / CGFloat(total))
    }
    private var processCount: String {
        card.processCount > 0 || card.devices.allSatisfy(\.processesVisible) ? "\(card.processCount)" : "—"
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                HStack(spacing: 8) {
                    Circle().fill(card.state.tint).frame(width: 8, height: 8).help(card.statusLabel)
                    Text("\(card.id)").fontWeight(.medium).lineLimit(1).minimumScaleFactor(0.75)
                }.frame(width: 56, alignment: .leading)
                if card.hasHealthIssue {
                    Label(card.statusLabel, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary).frame(width: 133, alignment: .leading)
                } else {
                    memoryBar.frame(width: 133, alignment: .leading)
                }
                HStack(spacing: 5) {
                    Sparkline(values: history)
                        .frame(width: 53, height: 18).help("最近 24 次采样")
                    Text(card.utilization.map { "\($0)%" } ?? "—")
                        .frame(width: 41, alignment: .trailing)
                }.frame(width: 105, alignment: .leading)
                Spacer()
                Text(processCount)
                    .foregroundStyle(card.processCount > 0 ? .primary : .secondary)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary).rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: 10).padding(.leading, 13)
            }
            .font(.system(size: 12.5)).monospacedDigit()
            .padding(.horizontal, 10)
            .frame(height: 41)
            .background(hovered && !expanded ? Color.primary.opacity(0.055) : .clear,
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel("物理卡 \(card.id)，\(card.statusLabel)，显存 \(memory(card.used, units: true))，计算利用率 \(card.utilization.map { "\($0)%" } ?? "未知")，进程数 \(processCount)")
        .accessibilityHint(expanded ? "收起详情" : "查看逻辑设备和进程")
    }

    private var memoryBar: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(memory(card.used))
                Text("/ \(memory(card.total, units: true))").foregroundStyle(.secondary)
            }
            .font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: 125, alignment: .leading)
            Capsule()
                .fill(.primary.opacity(0.09))
                .frame(width: 108, height: 4)
                .overlay(alignment: .leading) {
                    Capsule().fill(Color.accentColor.opacity(0.82))
                        .frame(width: fraction == 0 ? 0 : max(2, fraction * 108))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.32), value: fraction)
                }
        }
    }
}

private struct Sparkline: View {
    let values: [Int]
    var body: some View {
        Canvas { context, size in
            let baseline = size.height - 1
            var base = Path()
            base.move(to: CGPoint(x: 0, y: baseline))
            base.addLine(to: CGPoint(x: size.width, y: baseline))
            context.stroke(base, with: .color(.primary.opacity(0.12)), lineWidth: 1)
            guard let last = values.last, values.contains(where: { $0 > 0 }) else { return }
            var path = Path()
            let start = size.width * CGFloat(24 - values.count) / 23
            for (i, v) in values.enumerated() {
                let p = CGPoint(x: start + CGFloat(i) * size.width / 23, y: baseline - CGFloat(v) * (baseline - 1) / 100)
                if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            let color = Color.accentColor
            if values.count == 1 {
                let y = baseline - CGFloat(last) * (baseline - 1) / 100
                context.fill(Path(ellipseIn: CGRect(x: size.width - 3, y: y - 1.5, width: 3, height: 3)), with: .color(color))
            } else {
                context.stroke(path, with: .color(color), style: .init(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                path.addLine(to: CGPoint(x: size.width, y: baseline))
                path.addLine(to: CGPoint(x: start, y: baseline))
                context.fill(path, with: .linearGradient(Gradient(colors: [color.opacity(0.24), color.opacity(0.02)]),
                                                         startPoint: .zero, endPoint: CGPoint(x: 0, y: baseline)))
            }
        }.accessibilityHidden(true)
    }
}

private struct CardDetails: View {
    let card: Card

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack {
                Text(card.model.isEmpty ? "型号未知" : card.model).fontWeight(.semibold)
                Spacer()
                Text(card.statusLabel).foregroundStyle(.secondary)
            }
            ForEach(card.devices) { device in
                HStack(spacing: 6) {
                    Circle().fill(device.state.tint).frame(width: 5, height: 5)
                    Text("逻辑设备 \(device.id)")
                    if !device.healthy { Text(device.health.rawValue.capitalized) }
                    Spacer()
                    Text("\(memory(device.used)) / \(memory(device.total, units: true))")
                    Text(device.utilization.map { "\($0)%" } ?? "—").frame(width: 37, alignment: .trailing)
                }.foregroundStyle(.secondary)
                if !device.instances.isEmpty {
                    Text(device.instances.joined(separator: "  ·  ")).foregroundStyle(.secondary)
                }
                if device.jobs.isEmpty {
                    Text(device.processesVisible ? "无运行进程" : "未提供进程信息")
                        .foregroundStyle(.secondary).padding(.leading, 12)
                } else {
                    ForEach(Array(device.jobs.enumerated()), id: \.offset) { _, job in
                        HStack(spacing: 10) {
                            Text("PID \(String(job.pid))").foregroundStyle(.secondary)
                            Text((job.name as NSString).lastPathComponent).fontWeight(.medium)
                                .lineLimit(1).truncationMode(.middle).help(job.name)
                            Spacer(minLength: 0)
                            Text(memory(job.memory, units: true))
                        }.padding(.leading, 12)
                        if let id = job.instance { Text(id).foregroundStyle(.secondary).padding(.leading, 12) }
                    }
                }
            }
        }
        .font(.system(size: 11.5)).monospacedDigit().textSelection(.enabled)
        .padding(.horizontal, 12).padding(.bottom, 13)
    }
}
