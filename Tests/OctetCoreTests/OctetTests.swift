import XCTest
@testable import OctetCore

final class OctetTests: XCTestCase {
    func testConfigIncludesAliasesAndCycles() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = base.appendingPathComponent("hosts")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try """
        Host * !invalid *.net -danger
          User ignored
        Include "hosts/*.conf"
        Host=alpha BETA # skipped
          HostName example.org
          User = dev
        Match all
          HostName bad
        host ALPHA
          User ignored
        """.write(to: base.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        try "Include config\nHOST lab\n  HostName 10.0.0.1\n".write(
            to: folder.appendingPathComponent("a.conf"), atomically: true, encoding: .utf8)
        let hosts = try SSHConfig(directory: base).read()
        XCTAssertEqual(hosts.map(\.alias), ["lab", "alpha", "BETA"])
        XCTAssertTrue(hosts[0].matches("10.0"))
        XCTAssertTrue(hosts[1].matches("ALP"))
        XCTAssertEqual(hosts[2].destination, "dev@example.org")
        XCTAssertFalse(SSHConfig.valid("-oProxyCommand=bad"))
    }

    func testAscendDualChipAndCache() throws {
        let output = """
        __OCTET_PROVIDER__Ascend
        | NPU   Name                | Health        | Power(W)   Temp(C)    Hugepages-Usage(page) |
        | Chip  Phy-ID              | Bus-Id        | AICore(%)  Memory-Usage(MB) HBM-Usage(MB) |
        | 0     Ascend910           | OK            | 162.7      42       0 / 0 |
        | 0     0                   | 0000:9D:00.0  | 0       0 / 0         3171 / 65536 |
        | 0     Ascend910           | OK            | -          41       0 / 0 |
        | 1     1                   | 0000:9F:00.0  | 0       0 / 0         2890 / 65536 |
        | 1     Ascend910           | OK            | 168.3      43       0 / 0 |
        | 0     2                   | 0000:99:00.0  | 27      0 / 0         3152 / 65536 |
        | NPU   Chip                | Process id    | Process name | Process memory(MB) | Process id in container |
        | No running processes found in NPU 0   |
        | 1      0                  | 912           | python worker | 123 | 34 |
        """
        let topology = """

        __OCTET_MAP__
        NPU ID  Chip ID  Chip Logic ID   Chip Phy-ID  Chip Name
        0       0        4               0            Ascend910
        0       1        5               1            Ascend910
        0       2        -               -            Mcu
        1       0        7               2            Ascend910
        """
        var probe = Probe(options: HostOptions(), custom: [])
        let sample = try probe.parse(output + topology)
        XCTAssertEqual(sample.cards.map(\.state), [.idle, .busy])
        XCTAssertEqual(sample.cards[0].devices.map(\.id), ["4", "5"])
        XCTAssertEqual(sample.cards[0].total, 131072)
        XCTAssertEqual(sample.cards[0].used, 6061)
        XCTAssertEqual(sample.cards[1].devices[0].jobs.first?.pid, 912)
        XCTAssertEqual(sample.cards[1].utilization, 27)
        XCTAssertEqual(try probe.parse(output), sample)
        XCTAssertFalse(try probe.remoteCommand().contains("npu-smi info -m"))
    }

    func testAscendOneFailedChipKeepsSiblingDataAndMarksCardUnknown() throws {
        let output = """
        | 5           | Critical | 0.0  0  0 / 0 |
        | 0 10        | 0000:89:00.0 | 0  0 / 0  0 / 0 |
        | 5 Ascend910 | OK | 164.0  43  0 / 0 |
        | 1 11        | 0000:8B:00.0 | 40  0 / 0  3171 / 65536 |
        | NPU Chip | Process id | Process name | Process memory(MB) |
        | 5 1 | 123 | worker | 120 |
        """
        let sample = try Snapshot(architecture: "Ascend", devices: Parsers.ascend(output, topology: ""))
        let card = try XCTUnwrap(sample.slots[5])
        XCTAssertEqual(card.model, "Ascend910")
        XCTAssertEqual(card.state, .unknown)
        XCTAssertEqual(card.devices.map(\.state), [.unknown, .busy])
        XCTAssertNil(card.utilization)
        XCTAssertEqual(card.devices.last?.utilization, 40)
        XCTAssertEqual(card.devices.last?.jobs.first?.pid, 123)
    }

    func testP800ProcessOnIdleCoreAndL3() throws {
        let output = """
        |   0  P800 OAM           N/A   | 00000000:03:00.0 N/A |                    0 |
        | N/A   37C  N/A     93W / 400W |     32MiB / 98304MiB |      0%      Default |
        |                               |      0MiB /    96MiB |             Disabled |
        |   1  P800 OAM           N/A   | 00000000:16:00.0 N/A |                    0 |
        | N/A   38C  N/A     94W / 400W |      0MiB / 98304MiB |      0%      Default |
        |                               |      0MiB /    96MiB |             Disabled |
        | Processes:                                                                  |
        |    0   N/A  N/A        42      C   /opt/bin/python                    32MiB |
        """
        let sample = try Snapshot(architecture: "Kunlunxin", devices: Parsers.kunlun(output))
        XCTAssertEqual(sample.cards.map(\.model), ["P800 OAM", "P800 OAM"])
        XCTAssertEqual(sample.cards.map(\.state), [.busy, .idle])
        XCTAssertEqual(sample.cards[0].total, 98304)
        XCTAssertEqual(sample.cards[0].used, 32)
        XCTAssertEqual(sample.cards[0].devices.first?.jobs.first?.memory, 32)
        XCTAssertEqual(sample.slots.count, 8)
        XCTAssertNil(sample.slots[2])
    }

    func testKunlunVFGrouping() throws {
        let output = """
        | 0 P800 OAM N/A | 00000000:03:00.0 N/A | 0 |
        | N/A 37C | 0MiB / 98304MiB | 0% Default |
        | 1 P800 VF N/A | 00000000:03:00.1 N/A | 0 |
        | N/A 37C | 45604MiB / 49152MiB | 64% Default |
        | 2 P800 VF N/A | 00000000:03:00.2 N/A | 0 |
        | N/A 37C | 0MiB / 49152MiB | 0% Default |
        """
        let sample = try Snapshot(architecture: "Kunlunxin", devices: Parsers.kunlun(output))
        XCTAssertEqual(sample.cards.count, 1)
        XCTAssertEqual(sample.cards[0].devices.map(\.id), ["1", "2"])
        XCTAssertEqual(sample.cards[0].total, 98304)
        XCTAssertEqual(sample.cards[0].utilization, 32)
    }

    func testNVIDIAMIGAndUnavailableMetrics() throws {
        let output = """
        0, GPU-0, NVIDIA H100 80GB HBM3, 5120, 81559, [N/A]
        2, GPU-2, NVIDIA H100 80GB HBM3, [N/A], [N/A], [N/A]
        __OCTET_MIG__
        GPU 0: NVIDIA H100 80GB HBM3 (UUID: GPU-0)
          MIG 1g.10gb Device 0: (UUID: MIG-0)
        GPU 2: NVIDIA H100 80GB HBM3 (UUID: GPU-2)
        __OCTET_JOBS__
        MIG-0, 123, 5100, /usr/bin/run,worker
        GPU-0, 9, [N/A], python
        """
        let sample = try Snapshot(architecture: "NVIDIA", devices: Parsers.nvidia(output))
        XCTAssertEqual(sample.cards.count, 2)
        XCTAssertNil(sample.slots[1])
        XCTAssertEqual(sample.slots[2]?.state, .unknown)
        XCTAssertEqual(sample.cards[0].state, .busy)
        XCTAssertEqual(sample.cards[0].processCount, 2)
        let job = try XCTUnwrap(sample.cards[0].devices[0].jobs.first)
        XCTAssertEqual(job.instance, "MIG 0 · 1g.10gb")
        XCTAssertEqual(job.name, "/usr/bin/run,worker")
    }

    func testCustomCommandRoundTripAndMapping() throws {
        let p = CustomProbe(name: "Demo", command: """
        printf '%s\\n' 'D|0|3|New A|4|2048|0' 'D|1|5|New A|99|2048|80' 'P|5|72|worker|99'
        """)
        var probe = Probe(options: HostOptions(provider: p.id, mapping: "2: 3, 5"), custom: [p])
        let data = try CommandRunner.run("/bin/sh", ["-c", probe.remoteCommand()], timeout: 3)
        let sample = try probe.parse(data)
        XCTAssertEqual(sample.architecture, "Demo")
        XCTAssertEqual(sample.cards.map(\.id), [2])
        XCTAssertEqual(sample.cards.first?.state, .busy)
        XCTAssertEqual(sample.cards.first?.used, 103)
        XCTAssertEqual(sample.cards.first?.utilization, 40)
        XCTAssertThrowsError(try HostOptions(mapping: "0:1\n1:1").parsedMapping())
        XCTAssertThrowsError(try Parsers.custom("P|3|5|foo|1"))
        XCTAssertThrowsError(try Parsers.custom("D|0|0|A|4|1024|999"))
        XCTAssertThrowsError(try Parsers.custom("D|oops"))
        XCTAssertThrowsError(try probe.parse("connection failed"))
        XCTAssertThrowsError(try CustomProbe(name: "test", command: "true", executable: "foo;cmd").validate())
    }

    func testSSHFlagsTimeoutAndErrors() throws {
        let args = SSHSession.arguments(host: "compute")
        XCTAssertTrue(args.contains("BatchMode=yes") && args.contains("ControlMaster=no"))
        XCTAssertTrue(args.contains("StrictHostKeyChecking=yes"))
        XCTAssertFalse(args.contains("-n"))
        XCTAssertEqual(Array(args.suffix(3)), ["--", "compute", "sh -s"])
        XCTAssertThrowsError(try SSHSession(host: "-v", options: HostOptions(), custom: []))
        XCTAssertThrowsError(try CommandRunner.run("/bin/sleep", ["3"], timeout: 0.05))
        XCTAssertThrowsError(try CommandRunner.run("/bin/sh", ["-c", "echo err >&2; exit 2"], timeout: 1)) {
            XCTAssertEqual($0.localizedDescription, "err")
        }
    }
}
