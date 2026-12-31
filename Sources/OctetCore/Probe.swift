import Foundation

public struct CustomProbe: Codable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var command: String
    public var executable: String

    public init(id: String = UUID().uuidString, name: String = "", command: String = "", executable: String = "") {
        self.id = id
        self.name = name
        self.command = command
        self.executable = executable
    }

    public func validate() throws {
        guard !name.trimmed.isEmpty, !command.trimmed.isEmpty else {
            throw OctetError("请填写架构名称和监测指令。")
        }
        guard command.utf8.count < 16_384, !command.contains("\0") else {
            throw OctetError("指令过长或包含无效字符。")
        }
        guard !executable.hasPrefix("-"),
              executable.allSatisfy({ $0.isLetter || $0.isNumber || "_./-+".contains($0) }) else {
            throw OctetError("自动检测项只能填写一个可执行文件名或路径。")
        }
    }
}

public enum Vendor: String, CaseIterable {
    case ascend = "Ascend"
    case nvidia = "NVIDIA"
    case kunlun = "Kunlunxin"

    public var executable: String {
        switch self {
        case .ascend: return "npu-smi"
        case .nvidia: return "nvidia-smi"
        case .kunlun: return "xpu-smi"
        }
    }

    func command(topology: Bool) -> String {
        switch self {
        case .ascend:
            return "npu-smi info || exit 1" + (topology ? "\nprintf '\\n__OCTET_MAP__\\n'\nnpu-smi info -m 2>/dev/null || :" : "")
        case .nvidia:
            return """
            nvidia-smi --query-gpu=index,uuid,name,memory.used,memory.total,utilization.gpu --format=csv,noheader,nounits || exit 1
            printf '\\n__OCTET_MIG__\\n'
            nvidia-smi -L 2>/dev/null || :
            printf '\\n__OCTET_JOBS__\\n'
            nvidia-smi --query-compute-apps=gpu_uuid,pid,used_memory,process_name --format=csv,noheader,nounits ||
              nvidia-smi --query-compute-apps=gpu_uuid,pid,used_gpu_memory,process_name --format=csv,noheader,nounits ||
              echo __OCTET_NO_JOBS__
            """
        case .kunlun:
            return "xpu-smi"
        }
    }
}

public struct Probe {
    public let options: HostOptions
    private let probes: [CustomProbe]
    private var lastMap: String?
    private var mapDate = Date.distantPast

    public init(options: HostOptions, custom: [CustomProbe]) {
        self.options = options
        probes = custom
    }

    private static let marker = "__OCTET_PROVIDER__"
    private func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Only the remote shell interprets commands. Never interpolate a host into a script.
    public func remoteCommand() throws -> String {
        var script = """
        export LC_ALL=C
        PATH="$PATH:/usr/local/bin:/usr/local/sbin:/usr/local/Ascend/driver/tools:/usr/local/xpu/bin:/opt/xpu/bin"
        export PATH

        """
        let automatic = options.provider.isEmpty
        var candidates: [(String, String, String)] = []
        for v in Vendor.allCases where automatic || options.provider == v.rawValue {
            candidates.append((v.rawValue, v.executable, v.command(topology: Date().timeIntervalSince(mapDate) >= 60)))
        }
        for p in probes where automatic ? !p.executable.isEmpty : options.provider == p.id {
            try p.validate()
            candidates.append((p.id, p.executable, p.command))
        }
        guard !candidates.isEmpty else { throw OctetError("监测指令已移除，请在设置中重新选择架构。") }
        for (id, executable, command) in candidates {
            let test = automatic ? "command -v \(quote(executable)) >/dev/null 2>&1" : ":"
            script += """
            if \(test); then
              printf '\\n\(Self.marker)%s\\n' \(quote(id))
              sh -c \(quote(command)) && exit 0
              failed=1
            fi

            """
        }
        script += """
        if [ -n "$failed" ]; then exit 1; fi
        echo '未发现支持的监测工具，请检查驱动路径或添加自定义架构。' >&2
        exit 127
        """
        return "sh -c " + quote(script)
    }

    public mutating func parse(_ response: String) throws -> Snapshot {
        guard let marker = response.range(of: Self.marker, options: .backwards),
              let newline = response[marker.upperBound...].firstIndex(of: "\n") else {
            throw OctetError("远端没有返回有效的监测结果。")
        }
        let key = String(response[marker.upperBound..<newline]).trimmed
        let body = String(response[response.index(after: newline)...])
        let devices: [Device]
        var name = key
        switch Vendor(rawValue: key) {
        case .ascend:
            let parts = body.components(separatedBy: "__OCTET_MAP__")
            if parts.count > 1 {
                lastMap = parts[1]
                mapDate = Date()
            }
            devices = Parsers.ascend(parts[0], topology: lastMap ?? "")
        case .nvidia: devices = Parsers.nvidia(body)
        case .kunlun: devices = Parsers.kunlun(body)
        case nil:
            guard let p = probes.first(where: { $0.id == key }) else { throw OctetError("未识别的架构。") }
            devices = try Parsers.custom(body)
            name = p.name
        }
        return try Snapshot(architecture: name, devices: devices, mapping: options.parsedMapping())
    }
}
