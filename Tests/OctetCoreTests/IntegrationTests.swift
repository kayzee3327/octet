import XCTest
@testable import OctetCore

/// Exercise the exact shell invocation without contacting an SSH target.
final class IntegrationTests: XCTestCase {
    private func simulate(_ scripts: [String: String], using probe: inout Probe) throws -> Snapshot {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for (name, body) in scripts {
            let url = dir.appendingPathComponent(name)
            try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
        let script = "PATH=\"$1:/bin:/usr/bin\" " + (try probe.remoteCommand())
        let output = try CommandRunner.run("/bin/sh", ["-c", script, "fixture", dir.path], timeout: 4)
        return try probe.parse(output)
    }

    func testAutomaticDetectionAndSixteenDevices() throws {
        var probe = Probe(options: HostOptions(), custom: [])
        let fixture = #"""
        test "$1" = info || exit 2
        for card in 0 1 2 3 4 5 6 7; do
            for chip in 0 1; do
                d=$((card*2 + chip))
                if [ "$2" = -m ]; then
                    echo "$card $chip $d $d Ascend910"
                else
                    echo "| $card Ascend910 | OK | 140   42   0 / 0 |"
                    echo "| $chip $d | 0000:12:00.0 | 0  0 / 0    3100 / 65536 |"
                fi
            done
        done
        if [ "$2" != -m ]; then
            echo '| NPU Chip | Process id | Process name | Process memory(MB) |'
            echo '| 7 1 | 377 | worker | 142 |'
        fi
        """#
        let sample = try simulate(["npu-smi": fixture], using: &probe)
        XCTAssertEqual(sample.architecture, "Ascend")
        XCTAssertEqual(sample.cards.count, 8)
        XCTAssertEqual(sample.slots.compactMap { $0?.state }, Array(repeating: Occupancy.idle, count: 7) + [.busy])
        XCTAssertEqual(sample.cards[7].devices.last?.id, "15")
        XCTAssertEqual(sample.cards[7].devices.last?.jobs.first?.name, "worker")
        let next = try simulate(["npu-smi": fixture], using: &probe)
        XCTAssertEqual(next, sample)
    }

    func testAutomaticFallbackAndProcessMatch() throws {
        var probe = Probe(options: HostOptions(), custom: [])
        let fixture = #"""
        case "$1" in
            --query-gpu=*) echo '0, GPU-abc, NVIDIA H100, 43, 81920, 0' ;;
            -L) echo 'GPU 0: NVIDIA H100 (UUID: GPU-abc)' ;;
            --query-compute-apps=*) echo 'GPU-abc, 31, 43, /opt/bin/python' ;;
            *) exit 2 ;;
        esac
        """#
        let result = try simulate(["npu-smi": "exit 1", "nvidia-smi": fixture], using: &probe)
        XCTAssertEqual(result.architecture, "NVIDIA")
        XCTAssertEqual(result.cards.first?.state, .busy)
        XCTAssertEqual(result.cards.first?.processCount, 1)
        XCTAssertEqual(result.cards.first?.devices.first?.jobs.first?.memory, 43)
    }

    func testAscendMissingModelOnCriticalCardAndRecovery() throws {
        var probe = Probe(options: HostOptions(), custom: [])
        // A dropped 910C still has physical and logical IDs but both names are blank.
        let fixture = #"""
        for card in 0 1 2 3 4 5 6 7; do
            for chip in 0 1; do
                d=$((card*2 + chip))
                name=Ascend910
                if [ "$card" = "$failed_card" ]; then name=; fi
                if [ "$2" = -m ]; then
                    echo "$card $chip $d $d $name"
                elif [ -z "$name" ]; then
                    echo "| $card      | Critical | 0.0  0  0 / 0 |"
                    echo "| $chip $d   | 0000:89:00.0 | 0  0 / 0  0 / 0 |"
                else
                    echo "| $card $name | OK | 164.0  43  0 / 0 |"
                    echo "| $chip $d | 0000:9D:00.0 | 0  0 / 0  3171 / 65536 |"
                fi
            done
        done
        if [ "$2" != -m ]; then
            echo '| NPU Chip | Process id | Process name | Process memory(MB) |'
            echo '| 6 1 | 321 | worker | 1024 |'
        fi
        """#
        let sample = try simulate(["npu-smi": "failed_card=5\n" + fixture], using: &probe)
        XCTAssertEqual(sample.cards.count, 8)
        XCTAssertEqual(sample.slots.map { $0?.state }, [.idle, .idle, .idle, .idle, .idle, .unknown, .busy, .idle])
        let failed = try XCTUnwrap(sample.slots[5])
        XCTAssertEqual(failed.devices.map(\.id), ["10", "11"])
        XCTAssertEqual(failed.devices.map(\.health), [.critical, .critical])
        XCTAssertNil(failed.used)
        XCTAssertNil(failed.total)
        XCTAssertNil(failed.utilization)
        XCTAssertFalse(failed.devices.contains(where: \.processesVisible))
        XCTAssertEqual(sample.slots[6]?.devices.last?.jobs.first?.pid, 321)

        // The cached topology must not keep a recovered card gray.
        let next = try simulate(["npu-smi": "failed_card=\n" + fixture], using: &probe)
        XCTAssertEqual(next.slots[5]?.state, .idle)
        XCTAssertEqual(next.slots[5]?.total, 131072)
        XCTAssertEqual(next.slots[6]?.state, .busy)
    }

    func testOptInDetectionAndUnavailableMetrics() throws {
        let probe = CustomProbe(name: "Other", command: "my-smi list", executable: "my-smi")
        var auto = Probe(options: HostOptions(), custom: [probe])
        let sample = try simulate([
            "npu-smi": "exit 1", "nvidia-smi": "exit 1", "xpu-smi": "exit 1",
            "my-smi": "printf '%s\\n' 'D|0|01|X|-|-|-' 'D|2|02|X|8100|10000|0'"
        ], using: &auto)
        XCTAssertEqual(sample.architecture, "Other")
        XCTAssertEqual(sample.cards.map(\.state), [.unknown, .busy])
        let manual = CustomProbe(name: "Explicit", command: "do-not-auto-execute")
        let command = try Probe(options: HostOptions(), custom: [manual]).remoteCommand()
        XCTAssertFalse(command.contains(manual.command))
    }

    func testSystemOpenSSHConfigurationWithoutNetwork() throws {
        let parameters = SSHSession.arguments(host: "example.invalid")
        let output = try CommandRunner.run("/usr/bin/ssh", ["-G", "-F", "/dev/null"] + parameters, timeout: 3)
        XCTAssertTrue(output.contains("controlmaster false"))
        XCTAssertFalse(output.contains("controlpath /"))
        XCTAssertTrue(output.contains("controlpersist no"))
        XCTAssertTrue(output.contains("stdinnull no"))
        XCTAssertTrue(output.contains("forkafterauthentication no"))
        XCTAssertTrue(output.contains("batchmode yes"))
    }

    func testOutputBoundAndCancellation() throws {
        XCTAssertThrowsError(try CommandRunner.run("/usr/bin/yes", ["sample"], timeout: 3)) { error in
            XCTAssertTrue(error.localizedDescription.contains("2 MiB"))
        }
        XCTAssertThrowsError(try CommandRunner.run("/bin/sleep", ["2"], timeout: 5) { true }) { error in
            XCTAssertTrue(error is CancellationError)
        }
    }
}
