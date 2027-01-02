import Foundation

private extension String {
    var lines: [String] { split(whereSeparator: \.isNewline).map(String.init) }
    var words: [String] { split(whereSeparator: \.isWhitespace).map(String.init) }
    var columns: [String] {
        trimmingCharacters(in: CharacterSet(charactersIn: "| \t"))
            .components(separatedBy: "|").map(\.trimmed)
    }
    var number: Int? {
        guard let n = Int(trimmed), (0...1_000_000_000).contains(n) else { return nil }
        return n
    }
    var percent: Int? {
        guard let n = replacingOccurrences(of: "%", with: "").number, n <= 100 else { return nil }
        return n
    }

    func groups(_ pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: self, range: NSRange(startIndex..., in: self)) else { return nil }
        return (1..<match.numberOfRanges).map { i in
            Range(match.range(at: i), in: self).map { String(self[$0]) } ?? ""
        }
    }
}

enum Parsers {
    static func ascend(_ output: String, topology: String) -> [Device] {
        var logic: [String: String] = [:]
        for line in topology.lines {
            let f = line.replacingOccurrences(of: "|", with: " ").words
            guard f.count >= 3, f[0].number != nil, f[1].number != nil, f[2].number != nil else { continue }
            logic["\(f[0]).\(f[1])"] = f[2]
        }

        var devices = [String: Device]()
        var current: (board: Int, name: String, health: Device.Health)?
        let processTable = output.localizedCaseInsensitiveContains("Process id")
        var inJobs = false
        for line in output.lines where line.trimmed.hasPrefix("|") {
            let f = line.columns
            if line.localizedCaseInsensitiveContains("Process id") { inJobs = true; continue }
            guard f.count >= 3, let first = f[0].words.first?.number else { continue }
            let ids = f[0].words
            if inJobs {
                guard ids.count >= 2, f.count >= 4, let pid = f[1].number else { continue }
                devices["\(first).\(ids[1])"]?.jobs.append(Job(pid, f[2], f[3].number))
                continue
            }
            // A dropped NPU may report only the board ID and health, with a blank model.
            if let health = Device.Health(rawValue: f[1].uppercased()) {
                current = (first, ids.dropFirst().joined(separator: " "), health)
                continue
            }
            guard let board = current else { continue }
            current = nil
            let key = "\(board.board).\(first)"
            let fallback = ids.count > 1 && ids[1].number != nil ? ids[1] : key
            let data = f.dropFirst(2).joined(separator: " ")
            let metrics = data.words
            // HBM, when available, is the last pair. The earlier pair is host memory.
            let memory = data.groups(#"(\d+)\s*/\s*(\d+)\s*$"#)
            let total = memory?[1].number
            // A failed chip can return placeholder zeros, even for utilization.
            let readable = board.health != .critical && board.health != .unknown
            let valid = readable && (total ?? 0) > 0
            devices[key] = Device(id: logic[key] ?? fallback, physical: board.board, name: board.name,
                                  used: valid ? memory?[0].number : nil, total: valid ? total : nil,
                                  utilization: readable ? metrics.first?.percent : nil,
                                  processesVisible: readable && processTable, health: board.health)
        }
        return Array(devices.values)
    }

    static func nvidia(_ output: String) -> [Device] {
        let parts = output.components(separatedBy: "__OCTET_JOBS__")
        let gpu = parts[0].components(separatedBy: "__OCTET_MIG__")
        let visible = parts.count > 1 && !parts[1].contains("__OCTET_NO_JOBS__")
        var byID: [Int: Device] = [:]
        var owner: [String: Int] = [:]
        for line in gpu[0].lines {
            let f = line.components(separatedBy: ",").map(\.trimmed)
            guard f.count >= 6, let id = f[0].number else { continue }
            owner[f[1]] = id
            let end = f.count
            let model = f[2..<(end-3)].joined(separator: ", ").trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            byID[id] = Device(id: String(id), physical: id, name: model, used: f[end-3].number,
                              total: f[end-2].number, utilization: f[end-1].percent, processesVisible: visible)
        }
        var instanceNames: [String: String] = [:]
        if gpu.count > 1 {
            var parent: Int?
            for line in gpu[1].lines {
                if let id = line.groups(#"^GPU\s+(\d+):"#) {
                    parent = id[0].number
                } else if let parent,
                          let fields = line.groups(#"^\s*MIG\s+(.+?)\s+Device\s+(\d+):\s*\(UUID:\s*([^\)]+)\)"#) {
                    let tag = "MIG \(fields[1]) · \(fields[0])"
                    byID[parent]?.instances.append(tag)
                    owner[fields[2]] = parent
                    instanceNames[fields[2]] = tag
                }
            }
        }
        if visible {
            for line in parts[1].lines {
                let f = line.split(separator: ",", maxSplits: 3, omittingEmptySubsequences: false).map { String($0).trimmed }
                guard f.count == 4, let id = owner[f[0]], let pid = f[1].number else { continue }
                byID[id]?.jobs.append(Job(pid, f[3], f[2].number, instance: instanceNames[f[0]]))
            }
        }
        return Array(byID.values)
    }

    static func kunlun(_ output: String) -> [Device] {
        var current: (id: Int, name: String, slot: String)?
        var byID = [Int: Device]()
        var slots = [String: [Int]]()
        var inJobs = false
        let visible = output.contains("Processes:")
        for line in output.lines where line.trimmed.hasPrefix("|") {
            let f = line.columns
            if line.contains("Processes:") { inJobs = true; continue }
            if inJobs {
                guard let job = line.groups(#"^\|\s*(\d+)\s+(?:(?:N/A|\d+)\s+(?:N/A|\d+)\s+)?(\d+)\s+[A-Z+]+\s+(.+?)\s+(\d+|N/A)(?:\s*MiB)?\s*\|"#),
                      let id = job[0].number, let pid = job[1].number else { continue }
                byID[id]?.jobs.append(Job(pid, job[2], job[3].number))
                continue
            }
            guard f.count >= 3 else { continue }
            if let id = f[0].words.first?.number, f[1].contains(":") {
                var name = f[0].words.dropFirst()
                if let last = name.last, ["N/A", "Off", "On"].contains(last) { name = name.dropLast() }
                let slot = f[1].words.first?.split(separator: ".").first.map(String.init) ?? "#\(id)"
                current = (id, name.joined(separator: " "), slot)
            } else if let d = current, !f[0].isEmpty {
                let pair = f[1].groups(#"(\d+)\s*MiB\s*/\s*(\d+)\s*MiB"#)
                byID[d.id] = Device(id: String(d.id), physical: d.id, name: d.name,
                                     used: pair?[0].number, total: pair?[1].number,
                                     utilization: f[2].words.first?.percent, processesVisible: visible)
                slots[d.slot, default: []].append(d.id)
                current = nil  // The next line describes L3, not device memory.
            }
        }
        // A PF and its virtual functions may both be listed. Count their capacity only once.
        for ids in slots.values where ids.count > 1 {
            let vfs = ids.filter { byID[$0]?.name.hasSuffix(" VF") == true }
            guard !vfs.isEmpty, let board = ids.first(where: { !vfs.contains($0) }) ?? ids.first else { continue }
            for id in vfs { byID[id]?.physical = board }
            if !vfs.contains(board), let parent = byID.removeValue(forKey: board) {
                for id in vfs { byID[id]?.name = parent.name }
                byID[vfs[0]]?.jobs.append(contentsOf: parent.jobs)
            }
        }
        return Array(byID.values)
    }

    static func custom(_ output: String) throws -> [Device] {
        var devices = [String: Device]()
        var jobs = [String: [Job]]()
        for (i, line) in output.lines.enumerated() where !line.trimmed.isEmpty && !line.trimmed.hasPrefix("#") {
            let f = line.components(separatedBy: "|").map(\.trimmed)
            let problem = OctetError("自定义输出第 \(i + 1) 行格式有误，请检查字段、编号和单位。")
            switch f[0] {
            case "D":
                guard f.count == 7, let card = f[1].number, !f[2].isEmpty, !f[3].isEmpty, devices[f[2]] == nil,
                      f[4] == "-" || f[4].number != nil, f[5] == "-" || (f[5].number ?? 0) > 0,
                      f[6] == "-" || f[6].percent != nil else { throw problem }
                devices[f[2]] = Device(id: f[2], physical: card, name: f[3], used: f[4].number,
                                       total: f[5].number, utilization: f[6].percent)
            case "P":
                guard f.count == 5, let pid = f[2].number, f[4] == "-" || f[4].number != nil else { throw problem }
                jobs[f[1], default: []].append(Job(pid, f[3], f[4].number))
            default: throw problem
            }
        }
        for (id, list) in jobs {
            guard devices[id] != nil else { throw OctetError("进程指向不存在的逻辑设备 \(id)。") }
            devices[id]?.jobs = list
        }
        return Array(devices.values)
    }
}
