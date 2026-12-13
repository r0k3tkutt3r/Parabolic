import Darwin
import Foundation
import Testing
@testable import ParabolicKit

@Suite struct ProcessLedgerTests {
    private func spawnSleeper(in folder: URL) throws -> ChildProcess {
        try ChildProcess.spawn(executable: "/bin/sh", arguments: ["-c", "/bin/sleep 60 & wait"],
                               environment: [:], directory: folder)
    }

    private func groupIsGone(_ pid: pid_t) async -> Bool {
        for _ in 0..<100 {
            if kill(-pid, 0) == -1 && errno == ESRCH { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    @Test func nextLaunchKillsTheWholeGroupOfARecordedChild() async throws {
        let root = try temporaryRoot()
        let child = try spawnSleeper(in: root)
        #expect(getpgid(child.pid) == child.pid, "child leads its own process group")
        ProcessLedger(file: root.appending(path: "pids")).record(child.pid)

        ProcessLedger(file: root.appending(path: "pids")).reapOrphans()
        _ = await child.waitForExit()
        #expect(await groupIsGone(child.pid), "the shell and its sleep both died")
        #expect(try String(contentsOf: root.appending(path: "pids"), encoding: .utf8).isEmpty)
    }

    /// The leader exits at once; the sleep it started keeps the group alive, like a dev server left by a tool.
    private func spawnGroupWithDeadLeader(in folder: URL, ledger: ProcessLedger) async throws -> pid_t {
        let child = try ChildProcess.spawn(executable: "/bin/sh", arguments: ["-c", "/bin/sleep 60 & /bin/sleep 0.2"],
                                           environment: [:], directory: folder)
        ledger.record(child.pid)
        _ = await child.waitForExit()
        #expect(kill(-child.pid, 0) == 0, "the sleep outlives its leader")
        return child.pid
    }

    @Test func nextLaunchKillsAGroupWhoseLeaderAlreadyExited() async throws {
        let root = try temporaryRoot()
        let ledger = ProcessLedger(file: root.appending(path: "pids"))
        let group = try await spawnGroupWithDeadLeader(in: root, ledger: ledger)
        defer { kill(-group, SIGKILL) }
        ledger.reapOrphans()
        #expect(await groupIsGone(group))
    }

    @Test func quitTerminatesAGroupWhoseLeaderAlreadyExited() async throws {
        let root = try temporaryRoot()
        let ledger = ProcessLedger(file: root.appending(path: "pids"))
        let group = try await spawnGroupWithDeadLeader(in: root, ledger: ledger)
        defer { kill(-group, SIGKILL) }
        ledger.terminateAll()
        #expect(await groupIsGone(group))
    }

    @Test func aReusedPidIsLeftAlone() async throws {
        let root = try temporaryRoot()
        let child = try spawnSleeper(in: root)
        defer { kill(-child.pid, SIGKILL) }
        let pids = root.appending(path: "pids")
        try Data("\(child.pid) 1\n".utf8).write(to: pids)

        ProcessLedger(file: pids).reapOrphans()
        try await Task.sleep(for: .milliseconds(100))
        #expect(kill(child.pid, 0) == 0, "start time didn't match, so the live process survives")
    }
}
