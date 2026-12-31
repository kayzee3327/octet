import Foundation
import Darwin

/// One serial lane covers both a channel request and teardown of its master.
/// A new target cannot start polling while the previous target is shutting down.
public final class SSHSession: @unchecked Sendable {
    private static let lane = DispatchQueue(label: "app.octet.ssh", qos: .utility)
    private let alias: String
    private let directory: String
    private var socket: String { directory + "/master" }
    private var probe: Probe
    private let lock = NSLock()
    private var stopped = false
    private var isClosed: Bool { lock.withLock { stopped } }

    public init(host: String, options: HostOptions, custom: [CustomProbe]) throws {
        guard SSHConfig.valid(host) else { throw OctetError("SSH 别名无效。") }
        alias = host
        probe = Probe(options: options, custom: custom)
        // A private, short directory avoids the UNIX socket path limit on macOS.
        var buffer = Array("/tmp/octet.XXXXXXXX".utf8CString)
        guard mkdtemp(&buffer) != nil else { throw OctetError("无法创建 SSH 连接目录。") }
        directory = String(cString: buffer)
    }

    static func arguments(host: String, socket: String, command: String) -> [String] {
        ["-n", "-T", "-S", socket, "-o", "ControlMaster=auto", "-o", "ControlPersist=20s",
         "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "ConnectionAttempts=1",
         "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2",
         "-o", "StrictHostKeyChecking=yes", "-o", "ClearAllForwardings=yes",
         "-o", "RemoteCommand=none", "-o", "PermitLocalCommand=no",
         "-o", "ForwardAgent=no", "-o", "ForwardX11=no", "--", host, command]
    }

    public func sample() async throws -> Snapshot {
        try await withCheckedThrowingContinuation { continuation in
            Self.lane.async { [self] in
                do {
                    guard !isClosed else { throw CancellationError() }
                    let args = Self.arguments(host: alias, socket: socket, command: try probe.remoteCommand())
                    let response = try CommandRunner.run("/usr/bin/ssh", args, timeout: 15) { self.isClosed }
                    continuation.resume(returning: try probe.parse(response))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func close(completion: @escaping () -> Void = {}) {
        lock.withLock { stopped = true }
        Self.lane.async { [self] in
            defer { DispatchQueue.main.async { completion() } }
            if FileManager.default.fileExists(atPath: socket) {
                _ = try? CommandRunner.run("/usr/bin/ssh", ["-F", "/dev/null", "-S", socket, "-O", "exit", "--", alias], timeout: 2)
            }
            // ControlPersist also bounds the master's lifetime if the app crashes.
            _ = unlink(socket)
            _ = rmdir(directory)
        }
    }
}

enum CommandRunner {
    /// Drain both streams while the process runs. An SSH proxy may keep a pipe open
    /// after its parent exits, so the read loop never waits indefinitely for EOF.
    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval,
                    cancelled: () -> Bool = { false }) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = (environment["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let pipes = [Pipe(), Pipe()]
        process.standardOutput = pipes[0]
        process.standardError = pipes[1]
        var fds = pipes.map { pollfd(fd: $0.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0) }
        var data = [Data(), Data()]
        var buffer = [UInt8](repeating: 0, count: 16_384)
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        try process.run()
        defer {
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
            for pipe in pipes { try? pipe.fileHandleForReading.close() }
        }
        while true {
            if cancelled() { throw CancellationError() }
            if ProcessInfo.processInfo.systemUptime >= deadline { throw OctetError("采集超时，请检查网络或监测指令。") }
            let count = poll(&fds, 2, process.isRunning ? 60 : 0)
            if count < 0 {
                if errno == EINTR { continue }
                throw OctetError("无法读取 SSH 输出。")
            }
            if count == 0 {
                if !process.isRunning {
                    // Drain a possible final write racing with process termination.
                    if poll(&fds, 2, 0) <= 0 { break }
                } else { continue }
            }
            for i in 0...1 where fds[i].revents != 0 {
                let size = read(fds[i].fd, &buffer, buffer.count)
                if size > 0 {
                    data[i].append(buffer, count: size)
                    if data[i].count > 2_097_152 { throw OctetError("监测输出超过 2 MiB。") }
                } else if size == 0 || errno != EINTR {
                    fds[i].fd = -1
                }
            }
            if fds.allSatisfy({ $0.fd < 0 }) && !process.isRunning { break }
        }
        let output = String(decoding: data[0], as: UTF8.self)
        guard process.terminationStatus == 0 else {
            let message = String(decoding: data[1], as: UTF8.self).trimmed
            if message.contains("Host key verification failed") {
                throw OctetError("SSH 主机密钥尚未确认或已更改，请先在终端核对该主机。")
            }
            if message.contains("Permission denied") {
                throw OctetError("SSH 认证失败。请在终端确认密钥或 ssh-agent 可用于免交互登录。")
            }
            let detail = message.isEmpty ? output : message
            throw OctetError(detail.isEmpty ? "SSH 退出码 \(process.terminationStatus)" : String(detail.suffix(400)))
        }
        return output
    }
}
