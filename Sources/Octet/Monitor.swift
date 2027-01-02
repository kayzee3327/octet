import AppKit
import Combine
import OctetCore

struct Preferences: Codable, Equatable {
    var probes: [CustomProbe] = []
    var targets: [String: HostOptions] = [:]

    static func load() -> Preferences {
        if let data = UserDefaults.standard.data(forKey: "preferences"),
           let value = try? JSONDecoder().decode(Self.self, from: data) { return value }
        return Preferences()
    }

    func validate() throws {
        var names = Set(Vendor.allCases.map { $0.rawValue.lowercased() })
        for probe in probes {
            try probe.validate()
            let name = probe.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard names.insert(name).inserted else { throw OctetError("架构名称不能重复。") }
        }
        for (host, options) in targets {
            do { _ = try options.parsedMapping() }
            catch { throw OctetError("\(host) 的\(error.localizedDescription)") }
        }
    }
}

@MainActor
final class Monitor: ObservableObject {
    @Published private(set) var hosts: [SSHHost] = []
    @Published private(set) var configError: String?
    @Published private(set) var target: String?
    @Published private(set) var snapshot: Snapshot?
    @Published private(set) var problem: String?
    @Published private(set) var lastAttempt: Date?
    @Published private(set) var lastDuration: TimeInterval?
    @Published private(set) var loading = false
    @Published var choosing = true
    @Published var query = ""
    private(set) var preferences = Preferences.load()
    private(set) var history: [Int: [Int]] = [:]
    private var session: SSHSession?
    private var timer: Timer?
    private var monitoringActivity: NSObjectProtocol?
    private var configTask: Task<Void, Never>?
    var redraw: () -> Void = {}
    var settings: () -> Void = {}

    var filtered: [SSHHost] { hosts.filter { $0.matches(query) } }

    func readConfig(restore: Bool = false) {
        configTask?.cancel()
        configTask = Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try SSHConfig().read() }
            }.value
            guard !Task.isCancelled else { return }
            switch result {
            case .failure:
                hosts = []
                configError = "无法读取 ~/.ssh/config，请检查文件和访问权限。"
            case .success(let entries):
                hosts = entries
                configError = entries.isEmpty ? "请在 ~/.ssh/config 中添加具体的 Host 别名。" : nil
            }
            if restore, let last = UserDefaults.standard.string(forKey: "lastHost"),
               hosts.contains(where: { $0.alias == last }) {
                connect(last)
            }
        }
    }

    func choose() {
        readConfig()
        query = ""
        choosing = true
    }

    func connect(_ alias: String) {
        choosing = false
        query = ""
        if target == alias && session != nil { refresh(); return }
        stop()
        target = alias
        UserDefaults.standard.set(alias, forKey: "lastHost")
        start()
    }

    private func start() {
        guard let target else { return }
        do {
            session = try SSHSession(host: target, options: preferences.targets[target] ?? HostOptions(),
                                     custom: preferences.probes)
        } catch {
            problem = error.localizedDescription
            lastAttempt = Date()
            redraw()
            return
        }
        monitoringActivity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "刷新菜单栏中的加速卡状态"
        )
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer.tolerance = 0.15
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    func refresh() {
        guard !loading, let target else { return }
        guard let active = session else { start(); return }
        // Include SSH startup when needed, without counting the wait between polls.
        let started = ProcessInfo.processInfo.systemUptime
        loading = true
        Task {
            do {
                let data = try await active.sample()
                guard session === active, self.target == target else { return }
                if data.architecture != snapshot?.architecture { history = [:] }
                for card in data.cards {
                    if let percent = card.utilization {
                        history[card.id] = Array(((history[card.id] ?? []) + [percent]).suffix(24))
                    } else { history[card.id] = nil }
                }
                problem = nil
                snapshot = data
                lastDuration = ProcessInfo.processInfo.systemUptime - started
            } catch {
                guard session === active else { return }
                snapshot = nil
                history = [:]
                problem = error.localizedDescription
                lastDuration = nil
            }
            lastAttempt = Date()
            loading = false
            redraw()
        }
    }

    func stop(completion: @escaping () -> Void = {}) {
        timer?.invalidate()
        timer = nil
        if let monitoringActivity { ProcessInfo.processInfo.endActivity(monitoringActivity) }
        monitoringActivity = nil
        if let session { session.close(completion: completion) } else { completion() }
        session = nil
        loading = false
        snapshot = nil
        history = [:]
        lastAttempt = nil
        lastDuration = nil
        problem = nil
        redraw()
    }

    func resume() {
        if target != nil && session == nil { start() }
    }

    func disconnect() {
        target = nil
        UserDefaults.standard.removeObject(forKey: "lastHost")
        stop()
        choose()
    }

    func apply(_ value: Preferences) throws {
        try value.validate()
        let data = try JSONEncoder().encode(value)
        UserDefaults.standard.set(data, forKey: "preferences")
        let old = preferences
        preferences = value
        if let target, old.targets[target] != value.targets[target] || old.probes != value.probes {
            stop()
            start()
        }
    }

    #if DEBUG
    func previewFailure(loading: Bool) {
        snapshot = nil
        problem = "SSH 认证失败。请在终端确认密钥或 ssh-agent 可用于免交互登录。"
        lastAttempt = Date()
        lastDuration = nil
        self.loading = loading
    }

    func preview(_ data: Snapshot, duration: TimeInterval = 0.3, loading: Bool = false) {
        preferences = Preferences(probes: [CustomProbe(name: "AMD", command: "rocm-smi", executable: "rocm-smi")])
        hosts = (1...12).map {
            SSHHost(alias: String(format: "compute-%02d", $0), address: "node-\($0).example.org", user: "dev")
        }
        target = "compute-01"
        snapshot = data
        problem = nil
        choosing = false
        lastAttempt = Date()
        lastDuration = duration
        self.loading = loading
        for card in data.cards {
            let value = card.utilization ?? 0
            history[card.id] = (0..<24).map { i in
                min(100, Int(Double(value) * (0.8 + 0.35 * sin(Double(i + card.id) * 0.9))))
            }
        }
    }
    #endif
}
