import Foundation
import Darwin

public struct SSHHost: Equatable, Identifiable {
    public let alias: String
    public var address: String?
    public var user: String?
    public var id: String { alias }

    public init(alias: String, address: String? = nil, user: String? = nil) {
        self.alias = alias
        self.address = address
        self.user = user
    }

    public var destination: String {
        (user.map { $0 + "@" } ?? "") + (address ?? alias)
    }

    public func matches(_ query: String) -> Bool {
        let term = query.trimmed
        return term.isEmpty || alias.localizedCaseInsensitiveContains(term)
            || destination.localizedCaseInsensitiveContains(term)
    }
}

/// Enumerate concrete aliases only. OpenSSH itself resolves Match, ProxyJump,
/// wildcard defaults, authentication and the final destination at connection time.
public struct SSHConfig {
    private let directory: URL
    public init(directory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".ssh")) {
        self.directory = directory
    }

    public func read() throws -> [SSHHost] {
        var result: [SSHHost] = []
        var indexes: [String: Int] = [:]
        var active: [Int] = []
        var visited = Set<String>()

        func parse(_ file: URL, depth: Int) throws {
            guard depth < 16, visited.insert(file.standardizedFileURL.path).inserted else { return }
            let text = try String(contentsOf: file, encoding: .utf8)
            for line in text.split(whereSeparator: \.isNewline) {
                let words = Self.tokens(line)
                guard let keyword = words.first?.lowercased() else { continue }
                let args = words.dropFirst()
                switch keyword {
                case "include":
                    for pattern in args {
                        for url in expand(pattern) { try? parse(url, depth: depth + 1) }
                    }
                case "match":
                    active = []
                case "host":
                    active = []
                    for alias in args where Self.valid(alias) {
                        let key = alias.lowercased()
                        if indexes[key] == nil {
                            indexes[key] = result.count
                            result.append(SSHHost(alias: alias))
                        }
                        if let index = indexes[key] { active.append(index) }
                    }
                case "hostname", "user":
                    guard let value = args.first, !value.contains("%") else { continue }
                    for i in active {
                        if keyword == "hostname", result[i].address == nil { result[i].address = value }
                        if keyword == "user", result[i].user == nil { result[i].user = value }
                    }
                default:
                    break
                }
            }
        }
        try parse(directory.appendingPathComponent("config"), depth: 0)
        return result
    }

    static func valid(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix("-") &&
            name.allSatisfy { $0.isLetter || $0.isNumber || "._-:@+".contains($0) }
    }

    private func expand(_ pattern: String) -> [URL] {
        let path = (pattern as NSString).expandingTildeInPath
        let full = path.hasPrefix("/") ? path : directory.appendingPathComponent(path).path
        var matches = glob_t()
        defer { globfree(&matches) }
        guard glob(full, 0, nil, &matches) == 0, let paths = matches.gl_pathv else { return [] }
        return (0..<matches.gl_pathc).compactMap { index in
            paths[index].map { URL(fileURLWithPath: String(cString: $0)) }
        }
    }

    private static func tokens(_ line: Substring) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quoted = false, escaped = false
        for c in line {
            if escaped {
                current.append(c)
                escaped = false
            } else if c == "\\" {
                escaped = true
            } else if c == "\"" {
                quoted.toggle()
            } else if !quoted && c == "#" {
                break
            } else if !quoted && (c.isWhitespace || (c == "=" && tokens.count <= 1)) {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(c)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }
}
