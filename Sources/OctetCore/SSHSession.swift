import Foundation
import Darwin
import os

/// All I/O, including teardown on a host switch, runs on one serial queue.
public final class SSHSession: @unchecked Sendable {
    private static let lane = DispatchQueue(label: "app.octet.ssh", qos: .utility)
    private static let log = Logger(subsystem: "app.octet.monitor", category: "SSH")
    // npu-smi can take over 30 seconds to return the other cards after a device drops.
    private static let sampleTimeout: TimeInterval = 45
    private let launch: () throws -> CommandRunner
    private var shell: CommandRunner?
    private var probe: Probe
    private let lock = NSLock()
    private var stopped = false
    private var isClosed: Bool { lock.withLock { stopped } }

    public convenience init(host: String, options: HostOptions, custom: [CustomProbe]) throws {
        guard SSHConfig.valid(host) else { throw OctetError("SSH 别名无效。") }
        self.init(probe: Probe(options: options, custom: custom)) {
            try CommandRunner("/usr/bin/ssh", Self.arguments(host: host))
        }
    }

    init(probe: Probe, launch: @escaping () throws -> CommandRunner) {
        self.probe = probe
        self.launch = launch
    }

    static func arguments(host: String) -> [String] {
        // Own one foreground SSH channel. Neither join nor create a user's master.
        ["-T", "-S", "none", "-o", "ControlMaster=no", "-o", "ControlPersist=no",
         "-o", "StdinNull=no", "-o", "ForkAfterAuthentication=no", "-o", "SessionType=default",
         "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "ConnectionAttempts=1",
         "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2",
         "-o", "StrictHostKeyChecking=yes", "-o", "ClearAllForwardings=yes",
         "-o", "RemoteCommand=none", "-o", "PermitLocalCommand=no",
         "-o", "ForwardAgent=no", "-o", "ForwardX11=no", "--", host, "sh -s"]
    }

    public func sample() async throws -> Snapshot {
        try await withCheckedThrowingContinuation { continuation in
            Self.lane.async { [self] in
                continuation.resume(with: Result { try collect() })
            }
        }
    }

    private func collect() throws -> Snapshot {
        guard !isClosed else { throw CancellationError() }
        let command = try probe.remoteCommand()
        let reply: CommandRunner.Reply
        // Opening a new sshd session can be much slower than running the probe.
        // Wait for the shell before sending any monitoring command.
        let start = ProcessInfo.processInfo.systemUptime
        var ready = false
        do {
            let active: CommandRunner
            if let shell, shell.isRunning {
                active = shell
            } else {
                active = try launch()
                shell = active
                _ = try active.exchange(":", timeout: 30,
                                        timeoutMessage: "SSH 会话启动超时，请检查网络或远端登录环境。") { self.isClosed }
                let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
                Self.log.notice("SSH shell ready in \(ms) ms")
            }
            ready = true
            reply = try active.exchange(command, timeout: Self.sampleTimeout,
                timeoutMessage: "SSH 已连接，但采集设备状态超过 \(Int(Self.sampleTimeout)) 秒。请检查远端监测指令和设备状态。"
            ) { self.isClosed }
        } catch {
            // Never reuse a stream with a partial request or a late response.
            shell = nil
            if !isClosed {
                let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
                Self.log.error("SSH failure during \(ready ? "sampling" : "startup", privacy: .public), total \(ms) ms")
            }
            throw error
        }
        // A complete error reply or invalid device data leaves the shell in sync.
        guard reply.status == 0 else {
            Self.log.error("Remote probe exited with status \(reply.status)")
            throw OctetError("监测指令失败。\(reply.detail)")
        }
        do {
            return try probe.parse(reply.output)
        } catch {
            Self.log.error("Unable to parse probe output")
            throw error
        }
    }

    public func close(completion: @escaping () -> Void = {}) {
        lock.withLock { stopped = true }
        Self.lane.async { [self] in
            shell?.finish()
            shell = nil
            DispatchQueue.main.async { completion() }
        }
    }
}

final class CommandRunner {
    private static let outputLimit = 2_097_152

    struct Reply {
        let status: Int32
        let output: String
        let error: String
        var detail: String {
            let text = error.isEmpty ? output.trimmed : error
            return text.isEmpty ? "退出码 \(status)" : String(text.suffix(400))
        }
    }

    private let process = Process()
    private let exited = DispatchSemaphore(value: 0)
    private let input = Pipe()
    private let pipes = [Pipe(), Pipe()]
    var isRunning: Bool { process.isRunning }

    init(_ path: String, _ arguments: [String]) throws {
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = (environment["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin"
        process.environment = environment
        process.standardInput = input
        process.standardOutput = pipes[0]
        process.standardError = pipes[1]
        // A disconnect can race any write. Handle EPIPE locally without changing
        // the app's signal handlers, and never block on a large custom script.
        let fd = input.fileHandleForWriting.fileDescriptor
        guard fcntl(fd, F_SETNOSIGPIPE, 1) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
            throw OctetError("无法初始化 SSH 输入管道。")
        }
        process.terminationHandler = { [exited] _ in exited.signal() }
        try process.run()
    }

    /// EOF lets an idle sh -s exit cleanly. Bound the grace period on a dead link.
    func finish() {
        try? input.fileHandleForWriting.close()
        if process.isRunning { _ = exited.wait(timeout: .now() + .milliseconds(250)) }
    }

    deinit {
        try? input.fileHandleForWriting.close()
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
        }
        for pipe in pipes { try? pipe.fileHandleForReading.close() }
    }

    /// Each probe is already a quoted sh -c command. Isolate its stdin from
    /// sh -s and frame BOTH streams so even delayed stderr stays with its poll.
    func exchange(_ command: String, timeout: TimeInterval,
                  timeoutMessage: String = "采集超时，请检查网络或监测指令。",
                  cancelled: () -> Bool = { false }) throws -> Reply {
        let tag = "__OCTET_\(UUID().uuidString)__"
        let request = """
        \(command) </dev/null
        printf '\\n%d\\n\(tag)\\n' "$?"
        printf '\\n\(tag)\\n' >&2

        """
        return try readReply(request: Data(request.utf8), marker: Data("\n\(tag)\n".utf8),
                             timeout: timeout, timeoutMessage: timeoutMessage, cancelled: cancelled)
    }

    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval,
                    cancelled: () -> Bool = { false }) throws -> String {
        let runner = try CommandRunner(path, arguments)
        try runner.input.fileHandleForWriting.close()
        return try runner.readReply(request: Data(), marker: nil, timeout: timeout,
                                    timeoutMessage: "指令执行超时。", cancelled: cancelled).output
    }

    private func readReply(request: Data, marker: Data?, timeout: TimeInterval, timeoutMessage: String,
                           cancelled: () -> Bool) throws -> Reply {
        var fds = pipes.map { pollfd(fd: $0.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0) }
        fds.append(pollfd(fd: request.isEmpty ? -1 : input.fileHandleForWriting.fileDescriptor,
                          events: Int16(POLLOUT), revents: 0))
        var sent = 0
        var completed = 0
        var data = [Data(), Data()]
        var buffer = [UInt8](repeating: 0, count: 16_384)
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while true {
            if cancelled() { throw CancellationError() }
            if ProcessInfo.processInfo.systemUptime >= deadline { throw OctetError(timeoutMessage) }
            // A proxy may inherit a pipe. Drain pending bytes after exit without
            // waiting indefinitely for EOF.
            let running = process.isRunning
            let count = poll(&fds, 3, running ? 60 : 0)
            if count < 0 {
                if errno == EINTR { continue }
                throw OctetError("无法读取 SSH 输出。")
            }
            if count == 0 {
                if !running { break }
                continue
            }
            if fds[2].revents != 0 {
                let size = request.withUnsafeBytes {
                    write(fds[2].fd, $0.baseAddress!.advanced(by: sent), request.count - sent)
                }
                if size > 0 {
                    sent += size
                    if sent == request.count { fds[2].fd = -1 }
                } else if errno != EINTR && errno != EAGAIN {
                    // Drain the connection error from stderr before reporting it.
                    fds[2].fd = -1
                }
            }
            for i in 0...1 where fds[i].revents != 0 {
                let size = read(fds[i].fd, &buffer, buffer.count)
                if size > 0 {
                    let oldCount = data[i].count
                    data[i].append(buffer, count: size)
                    if let marker {
                        let start = max(0, oldCount - marker.count + 1)
                        if let range = data[i].range(of: marker, in: start..<data[i].count) {
                            data[i].removeSubrange(range.lowerBound...)
                            completed += 1
                            fds[i].fd = -1
                        }
                    }
                    // Allow space for the delimiter and the shell's exit status.
                    let overhead = marker.map { $0.count + 4 } ?? 0
                    if data[i].count > Self.outputLimit + overhead { throw OctetError("监测输出超过 2 MiB。") }
                } else if size == 0 || errno != EINTR {
                    fds[i].fd = -1
                }
            }
            if fds[0].fd < 0 && fds[1].fd < 0 {
                if marker != nil || !process.isRunning { break }
            }
        }
        guard data[1].count <= Self.outputLimit else { throw OctetError("监测输出超过 2 MiB。") }
        let message = String(decoding: data[1], as: UTF8.self).trimmed
        if marker != nil {
            guard completed == 2, sent == request.count, let split = data[0].lastIndex(of: 10),
                  let status = Int32(String(decoding: data[0][(split + 1)...], as: UTF8.self)) else {
                throw Self.connectionError(message)
            }
            guard split <= Self.outputLimit else { throw OctetError("监测输出超过 2 MiB。") }
            return Reply(status: status, output: String(decoding: data[0][..<split], as: UTF8.self), error: message)
        }
        let reply = Reply(status: process.terminationStatus, output: String(decoding: data[0], as: UTF8.self), error: message)
        guard reply.status == 0 else { throw OctetError(reply.detail) }
        return reply
    }

    private static func connectionError(_ message: String) -> OctetError {
        if message.contains("Host key verification failed") {
            return OctetError("SSH 主机密钥尚未确认或已更改，请先在终端核对该主机。")
        }
        if message.contains("Permission denied") {
            return OctetError("SSH 认证失败。请在终端确认密钥或 ssh-agent 可用于免交互登录。")
        }
        return OctetError(message.isEmpty ? "SSH 会话已断开。" : "SSH 会话已断开。\(message.suffix(400))")
    }
}
