import XCTest
@testable import OctetCore

final class SSHSessionTests: XCTestCase {
    private func demo(_ command: String) -> Probe {
        let custom = CustomProbe(name: "Demo", command: command)
        return Probe(options: HostOptions(provider: custom.id), custom: [custom])
    }

    func testShellKeepsRequestsAndErrorsSeparate() throws {
        let shell = try CommandRunner("/bin/sh", ["-s"])
        let first = try shell.exchange("sh -c 'printf partial; printf warning >&2; exit 7'", timeout: 2)
        XCTAssertEqual(first.status, 7)
        XCTAssertEqual(first.output, "partial")
        XCTAssertEqual(first.error, "warning")

        // A command reading stdin must never swallow the framing or the next poll.
        let second = try shell.exchange("sh -c 'cat; printf second'", timeout: 2)
        XCTAssertEqual(second.status, 0)
        XCTAssertEqual(second.output, "second")
        XCTAssertTrue(second.error.isEmpty)
    }

    func testLargeRequestsAndConcurrentOutput() throws {
        let shell = try CommandRunner("/bin/sh", ["-s"])
        let payload = String(repeating: "abcd", count: 32_768)
        let reply = try shell.exchange("printf '%s' '\(payload)'; printf '%s' '\(payload)' >&2", timeout: 4)
        XCTAssertEqual(reply.output, payload)
        XCTAssertEqual(reply.error, payload)
        XCTAssertThrowsError(try shell.exchange("yes", timeout: 4)) {
            XCTAssertTrue($0.localizedDescription.contains("2 MiB"))
        }
    }

    func testMissingFrameAndTimeout() throws {
        let broken = try CommandRunner("/bin/sh", ["-c", "printf 'unfinished\\n0'; exit 0"])
        XCTAssertThrowsError(try broken.exchange(":", timeout: 1)) {
            XCTAssertTrue($0.localizedDescription.contains("断开"))
        }
        let blocked = try CommandRunner("/bin/sleep", ["5"])
        XCTAssertThrowsError(try blocked.exchange(":", timeout: 0.1, timeoutMessage: "startup")) {
            XCTAssertEqual($0.localizedDescription, "startup")
        }
    }

    func testCloseInterruptsSlowLoginBeforeNextTarget() async throws {
        let started = expectation(description: "login started")
        let closed = expectation(description: "session closed")
        let session = SSHSession(probe: demo("exit 1")) {
            let blocked = try CommandRunner("/bin/sleep", ["8"])
            started.fulfill()
            return blocked
        }
        let pending = Task { try await session.sample() }
        await fulfillment(of: [started], timeout: 2)
        session.close { closed.fulfill() }
        await fulfillment(of: [closed], timeout: 2)
        do {
            _ = try await pending.value
            XCTFail("Expected login to be cancelled")
        } catch is CancellationError {}
    }

    func testReopenAfterDisconnectAndReuseUntilClosed() async throws {
        let probe = demo("printf 'D|0|0|Demo|0|1024|0'")
        var launches = 0
        let session = SSHSession(probe: probe) {
            launches += 1
            if launches == 1 {
                return try CommandRunner("/bin/sh", ["-c", "echo 'Permission denied' >&2; exit 255"])
            }
            return try CommandRunner("/bin/sh", ["-c", "echo login; exec sh -s"])
        }
        do {
            _ = try await session.sample()
            XCTFail("Expected authentication error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("SSH 认证失败"))
        }
        let first = try await session.sample()
        let second = try await session.sample()
        XCTAssertEqual(first.cards.first?.state, .idle)
        XCTAssertEqual(first, second)
        XCTAssertEqual(launches, 2)
        await withCheckedContinuation { done in session.close { done.resume() } }
        do {
            _ = try await session.sample()
            XCTFail("Closed session must not restart")
        } catch is CancellationError {}
        XCTAssertEqual(launches, 2)
    }

    func testCommandAndParseFailuresDoNotRestartShell() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let probe = demo("""
        if [ ! -e first ]; then touch first; echo 'driver busy' >&2; exit 1; fi
        if [ ! -e second ]; then touch second; echo malformed; exit 0; fi
        printf 'D|0|0|Demo|0|1024|0'
        """)
        var launches = 0
        let session = SSHSession(probe: probe) {
            launches += 1
            return try CommandRunner("/bin/sh", ["-c", "cd \"$1\" || exit 1; exec sh -s", "fixture", dir.path])
        }
        defer { session.close() }
        for expected in ["driver busy", "格式有误"] {
            do {
                _ = try await session.sample()
                XCTFail("Expected probe to fail")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains(expected), error.localizedDescription)
            }
        }
        let sample = try await session.sample()
        XCTAssertEqual(sample.cards.first?.state, .idle)
        XCTAssertEqual(launches, 1)
    }
}
