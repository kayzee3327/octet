import Foundation

public struct OctetError: LocalizedError, Equatable {
    public let message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

public enum Occupancy: String {
    case idle = "空闲"
    case busy = "占用"
    case unknown = "未知"
}

public struct Job: Equatable {
    public let pid: Int
    public let name: String
    public let memory: Int?
    public let instance: String?

    init(_ pid: Int, _ name: String, _ memory: Int?, instance: String? = nil) {
        self.pid = pid
        self.name = name
        self.memory = memory
        self.instance = instance
    }
}

/// Memory is in MiB. Keep missing metrics distinct from actual zeroes.
public struct Device: Equatable, Identifiable {
    public enum Health: String {
        case ok = "OK", warning = "WARNING", alarm = "ALARM", critical = "CRITICAL", unknown = "UNKNOWN"
    }

    public let id: String
    public var physical: Int
    public var name: String
    public var used: Int?
    public var total: Int?
    public var utilization: Int?
    public var jobs: [Job] = []
    public var processesVisible = true
    public var health: Health = .ok
    public var healthy: Bool { health == .ok }
    public var instances: [String] = []

    public var state: Occupancy {
        guard healthy else { return .unknown }
        if !jobs.isEmpty || (utilization ?? 0) > 0 { return .busy }
        // Allow for memory reserved by the driver or firmware.
        if let used, let total, used > max(1024, total / 20) { return .busy }
        guard utilization != nil || (used != nil && total != nil && processesVisible)
        else { return .unknown }
        if !processesVisible && used == nil { return .unknown }
        return .idle
    }
}

public struct Card: Identifiable, Equatable {
    public let id: Int
    public let devices: [Device]
    public var model: String { devices.first { !$0.name.isEmpty }?.name ?? "" }
    public var hasHealthIssue: Bool { devices.contains { !$0.healthy } }
    public var processCount: Int { Set(devices.flatMap(\.jobs).map(\.pid)).count }
    public var state: Occupancy {
        if hasHealthIssue { return .unknown }
        if devices.contains(where: { $0.state == .busy }) { return .busy }
        return devices.contains(where: { $0.state == .unknown }) ? .unknown : .idle
    }

    private func sum(_ key: KeyPath<Device, Int?>) -> Int? {
        let values = devices.compactMap { $0[keyPath: key] }
        return values.count == devices.count ? values.reduce(0, +) : nil
    }
    public var used: Int? { sum(\.used) }
    public var total: Int? { sum(\.total) }
    public var utilization: Int? {
        sum(\.utilization).map { Int((Double($0) / Double(devices.count)).rounded()) }
    }
}

public struct Snapshot: Equatable {
    public let architecture: String
    public let cards: [Card]
    public var slots: [Card?] {
        if cards.allSatisfy({ $0.id < 8 }) {
            return (0..<8).map { index in cards.first { $0.id == index } }
        }
        return (0..<8).map { $0 < cards.count ? cards[$0] : nil }
    }

    public init(architecture: String, devices: [Device], mapping: [String: Int] = [:]) throws {
        guard !devices.isEmpty else { throw OctetError("没有读到设备数据，请检查监测指令和输出格式。") }
        guard Set(devices.map(\.id)).count == devices.count else {
            throw OctetError("逻辑设备编号重复，请检查监测输出。")
        }
        self.architecture = architecture
        let groups = Dictionary(grouping: devices) { mapping[$0.id] ?? $0.physical }
        self.cards = groups.map { id, members in
            Card(id: id, devices: members.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending })
        }.sorted { $0.id < $1.id }
    }
}

public struct HostOptions: Codable, Equatable {
    public var provider: String
    public var mapping: String
    public init(provider: String = "", mapping: String = "") {
        self.provider = provider
        self.mapping = mapping
    }

    public func parsedMapping() throws -> [String: Int] {
        var result: [String: Int] = [:]
        for line in mapping.components(separatedBy: .newlines) where !line.trimmed.isEmpty {
            let parts = line.components(separatedBy: ":")
            guard parts.count == 2, let card = Int(parts[0].trimmed), card >= 0 else {
                throw OctetError("映射格式应为「物理卡: 逻辑设备, 逻辑设备」。")
            }
            for key in parts[1].components(separatedBy: ",").map(\.trimmed) {
                guard !key.isEmpty, result[key] == nil else {
                    throw OctetError("逻辑设备编号不能为空或重复。")
                }
                result[key] = card
            }
        }
        return result
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
