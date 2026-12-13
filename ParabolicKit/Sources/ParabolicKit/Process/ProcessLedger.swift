import Darwin
import Foundation
import Synchronization

/// The `pids` file: one `pid startTime` line per live child process group, so a later launch can
/// kill what a crashed one left behind. The start time guards against signalling a reused pid.
struct ProcessLedger: Sendable {
    struct Entry: Hashable {
        let pid: pid_t
        let startTime: UInt64
    }

    let file: URL
    /// One lock for every ledger value, since several can point at the same file.
    private static let lock = Mutex(())

    func record(_ pid: pid_t) {
        guard let startTime = Self.startTime(of: pid) else { return }
        Self.lock.withLock { _ in write(read() + [Entry(pid: pid, startTime: startTime)]) }
    }

    func forget(_ pid: pid_t) {
        Self.lock.withLock { _ in write(read().filter { $0.pid != pid }) }
    }

    /// On launch: everything recorded is an orphan of a previous run.
    func reapOrphans() {
        Self.lock.withLock { _ in
            for entry in read() where Self.isAlive(entry) { kill(-entry.pid, SIGKILL) }
            write([])
        }
    }

    /// On quit: ask every group to exit. Entries stay until each harness sees its child exit,
    /// so a child that ignores SIGTERM is still reaped on the next launch.
    func terminateAll() {
        Self.lock.withLock { _ in
            for entry in read() where Self.isAlive(entry) { kill(-entry.pid, SIGTERM) }
        }
    }

    private func read() -> [Entry] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ")
            guard parts.count == 2, let pid = pid_t(parts[0]), let start = UInt64(parts[1]) else { return nil }
            return Entry(pid: pid, startTime: start)
        }
    }

    private func write(_ entries: [Entry]) {
        let text = entries.map { "\($0.pid) \($0.startTime)\n" }.joined()
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: file, options: .atomic)
    }

    private static func isAlive(_ entry: Entry) -> Bool {
        startTime(of: entry.pid) == entry.startTime
    }

    /// Microseconds since the epoch at which `pid` started, or nil if no such process.
    static func startTime(of pid: pid_t) -> UInt64? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return UInt64(start.tv_sec) * 1_000_000 + UInt64(start.tv_usec)
    }
}
