import Darwin

/// Finds and ends everything started from a process that leads a session, such as a terminal's shell.
/// A shell with job control puts each job in a process group of its own, so signalling the shell's
/// group would miss them.
enum ProcessTree {
    typealias Entry = ProcessLedger.Entry

    private struct Running {
        let entry: Entry
        let parent: pid_t
    }

    static func entry(for pid: pid_t) -> Entry? {
        ProcessLedger.startTime(of: pid).map { Entry(pid: pid, startTime: $0) }
    }

    /// What runs in the leaders' sessions, themselves included, plus every descendant that left for a
    /// session of its own. A session outlives its leader, and until it's empty its id isn't reused.
    static func running(under leaders: [Entry]) -> Set<Entry> { running(under: leaders, in: snapshot()) }

    static func running(among entries: Set<Entry>) -> Set<Entry> { entries.intersection(snapshot().map(\.entry)) }

    /// Hangs up on them, as closing a terminal does, and kills what is left after `grace`. Blocks until then.
    static func end(under leaders: [Entry], grace: Duration = .milliseconds(500)) {
        // Remembered from the start: once its parent dies, a descendant in another session can't be traced back.
        var family = running(under: leaders)
        for entry in family {
            kill(entry.pid, SIGHUP)
            // A stopped job gets the hangup only once it runs again.
            kill(entry.pid, SIGCONT)
        }
        let deadline = ContinuousClock.now + grace
        while true {
            let all = snapshot()
            family = family.intersection(all.map(\.entry)).union(running(under: leaders, in: all))
            guard !family.isEmpty, ContinuousClock.now < deadline else { break }
            usleep(20_000)
        }
        // More than once, for a process that forked as it was killed.
        for _ in 0..<5 where !family.isEmpty {
            family.forEach { kill($0.pid, SIGKILL) }
            usleep(20_000)
            let all = snapshot()
            family = family.intersection(all.map(\.entry)).union(running(under: leaders, in: all))
        }
    }

    private static func running(under leaders: [Entry], in all: [Running]) -> Set<Entry> {
        let startTimes = Dictionary(all.map { ($0.entry.pid, $0.entry.startTime) }) { first, _ in first }
        // A pid that now belongs to a later process says the leader and its session are gone.
        let sessions = Set(leaders.filter { startTimes[$0.pid, default: $0.startTime] == $0.startTime }.map(\.pid))
        guard !sessions.isEmpty else { return [] }
        let children = Dictionary(grouping: all, by: \.parent)
        var family: Set<Entry> = []
        var unvisited = all.filter { sessions.contains($0.entry.pid) || sessions.contains(getsid($0.entry.pid)) }
        while let next = unvisited.popLast() {
            if family.insert(next.entry).inserted { unvisited += children[next.entry.pid] ?? [] }
        }
        return family
    }

    /// Every process but the dead ones still waiting for their parent to notice.
    private static func snapshot() -> [Running] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0 else { return [] }
        // Room for what starts between the two calls.
        size += 64 * MemoryLayout<kinfo_proc>.stride
        var processes = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
        guard sysctl(&mib, u_int(mib.count), &processes, &size, nil, 0) == 0 else { return [] }
        return processes.prefix(size / MemoryLayout<kinfo_proc>.stride).compactMap { info in
            guard info.kp_proc.p_pid > 0, Int32(info.kp_proc.p_stat) != SZOMB else { return nil }
            return Running(entry: Entry(pid: info.kp_proc.p_pid, startTime: ProcessLedger.startTime(info)),
                           parent: info.kp_eproc.e_ppid)
        }
    }
}
