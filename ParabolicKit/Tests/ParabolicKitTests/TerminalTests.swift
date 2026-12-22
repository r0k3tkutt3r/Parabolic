import Darwin
import Foundation
import Testing
@testable import ParabolicKit

@MainActor @Suite struct TerminalPaneTests {
    private let store: AgentStore
    private let agent: AgentSession

    init() throws {
        let root = try temporaryRoot()
        store = AgentStore(root: root)
        agent = store.createAgent(harness: .claude, model: "haiku", folder: root)
        store.arrange { $0.show(agent.id) }
    }

    private var shown: [PaneLayout.Content] { store.layout.panes.map(\.content) }

    @Test func togglingOpensItBelowTheAgentWithTheKeyboardAndHidesItAgain() {
        var closed: [AgentID] = []
        store.onCloseTerminal = { closed.append($0) }
        store.toggleTerminal()
        #expect(shown == [.agent(agent.id), .terminal(agent.id)])
        #expect(store.layout.focused.content == .terminal(agent.id))
        guard case .split(.column, _, _) = store.layout.root else { Issue.record("not below the agent"); return }

        store.toggleTerminal()
        #expect(shown == [.agent(agent.id)])
        #expect(closed.isEmpty, "a hidden shell keeps running")
    }

    @Test func closingItsPaneEndsTheShell() {
        var closed: [AgentID] = []
        store.onCloseTerminal = { closed.append($0) }
        store.toggleTerminal()
        #expect(store.closePane(store.layout.focusedID))
        #expect(shown == [.agent(agent.id)])
        #expect(closed == [agent.id])
    }

    @Test func closingALoneTerminalBringsTheAgentBack() {
        store.toggleTerminal()
        store.closePane(store.layout.panes[0].id)
        #expect(shown == [.terminal(agent.id)])
        #expect(store.closePane(store.layout.focusedID))
        #expect(shown == [.agent(agent.id)])
        #expect(!store.closePane(store.layout.focusedID), "the last pane is the window's to close")
    }

    @Test func itOpensAsAPaneOfItsOwnBesideFour() {
        for _ in 0..<3 { store.arrange { $0.split(.row, content: .newChat(folder: nil)) } }
        store.arrange { $0.show(agent.id) }
        store.toggleTerminal()
        #expect(store.layout.panes.count == 5 && store.layout.focused.content == .terminal(agent.id))
    }

    @Test func aWindowTooSmallForItSaysSo() {
        store.paneRoom = CGSize(width: 400, height: 300)
        #expect(store.terminalRefusal == .noRoom && !store.canToggleTerminal)
        #expect(store.availability(of: .terminal).reason?.contains("window bigger") == true)
        store.toggleTerminal()
        #expect(!store.layout.shows(.terminal(agent.id)))
    }

    @Test func aFullGridHasNoRoomForIt() {
        for _ in 0..<7 { store.arrange { $0.split(.row, content: .newChat(folder: nil)) } }
        store.arrange { $0.show(agent.id) }
        #expect(!store.canToggleTerminal)
        store.toggleTerminal()
        #expect(!store.layout.shows(.terminal(agent.id)))
        #expect(store.layout.focusedAgent == agent.id)
    }

    @Test func aNewChatHasNoTerminal() {
        store.arrange { $0.set(.newChat(folder: nil), in: $0.focusedID) }
        #expect(!store.canToggleTerminal)
    }
}

/// Real shells on real pseudo-terminals, with the job control that puts every job in a process group of its own.
@Suite(.serialized) struct ShellsTests {
    /// Runs `script` in an interactive shell that leads its own session, and waits for it to say "ready".
    private func shell(_ script: String) async throws -> pid_t {
        var primary: Int32 = 0, secondary: Int32 = 0
        var name = [CChar](repeating: 0, count: 128)
        try #require(openpty(&primary, &secondary, &name, nil, nil) == 0)
        defer { close(secondary) }
        var actions = posix_spawn_file_actions_t(nil as OpaquePointer?)
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        // Opening it by name in the new session makes it the controlling terminal.
        posix_spawn_file_actions_addopen(&actions, 0, name, O_RDWR, 0)
        posix_spawn_file_actions_adddup2(&actions, 0, 1)
        posix_spawn_file_actions_adddup2(&actions, 0, 2)
        var attributes = posix_spawnattr_t(nil as OpaquePointer?)
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        let argv: [UnsafeMutablePointer<CChar>?] = ["zsh", "-f", "-i"].map { (argument: String) in strdup(argument) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = ["PATH=/usr/bin:/bin", "TERM=dumb"].map { (variable: String) in strdup(variable) } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        try #require(posix_spawn(&pid, "/bin/zsh", &actions, &attributes, argv, envp) == 0)
        let shell = pid
        // Reaped as it exits, as the terminal view does.
        DispatchQueue.global().async { var status: Int32 = 0; waitpid(shell, &status, 0) }

        let line = Array((script + "; echo re''ady\n").utf8)
        _ = line.withUnsafeBytes { write(primary, $0.baseAddress, $0.count) }
        let handle = FileHandle(fileDescriptor: primary, closeOnDealloc: false)
        let reader = PipeReader(handle)
        var output = ""
        for await chunk in reader.chunks {
            output += String(decoding: chunk, as: UTF8.self)
            if output.contains("ready") { break }
        }
        #expect(output.contains("ready"))
        return pid
    }

    private func family(of shell: pid_t) -> Set<ProcessLedger.Entry> {
        ProcessTree.running(under: [ProcessTree.entry(for: shell)].compactMap(\.self))
    }

    private func pids(in file: URL) throws -> [pid_t] {
        try String(contentsOf: file, encoding: .utf8).split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) }
    }

    private func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

    @Test(.timeLimit(.minutes(1))) @MainActor func endingAShellEndsEverythingStartedFromIt() async throws {
        let root = try temporaryRoot()
        let jobs = root.appending(path: "jobs")
        // A plain job, one told to ignore the hangup, a disowned one, and one in a session of its own.
        let pid = try await shell("""
            sleep 300 & echo $! >> \(jobs.path); nohup sleep 301 >/dev/null 2>&1 & echo $! >> \(jobs.path); \
            sleep 302 &! echo $! >> \(jobs.path); \
            perl -MPOSIX -e 'if (my $p = fork) { print "$p\\n"; $| = 1; sleep 303 } else { POSIX::setsid(); exec "sleep", "304" }' >> \(jobs.path) &; \
            sleep 1
            """)
        let started = try pids(in: jobs)
        #expect(started.count >= 3)
        #expect(started.allSatisfy(isAlive))
        let family = self.family(of: pid)
        #expect(family.count == 6, "the shell, three sleeps, perl and its sleep")

        let ledger = ProcessLedger(file: root.appending(path: "pids"))
        let shells = Shells(ledger: ledger)
        shells.started(pid)
        await shells.end(pid)
        #expect(family.allSatisfy { !isAlive($0.pid) })
        #expect(try pids(in: ledger.file).isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) @MainActor func quittingEndsEveryShellBeforeItReturns() async throws {
        let root = try temporaryRoot()
        let shells = Shells(ledger: ProcessLedger(file: root.appending(path: "pids")))
        var family: [ProcessLedger.Entry] = []
        for _ in 0..<2 {
            let pid = try await shell("nohup sleep 300 >/dev/null 2>&1 &")
            shells.started(pid)
            family += self.family(of: pid)
        }
        #expect(family.count == 4)
        shells.endAll()
        #expect(ProcessTree.running(among: Set(family)).isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) @MainActor func nextLaunchEndsTheJobsOfAShellThatDiedWithTheApp() async throws {
        let root = try temporaryRoot()
        let ledger = ProcessLedger(file: root.appending(path: "pids"))
        let pid = try await shell("nohup sleep 300 >/dev/null 2>&1 &!")
        ledger.record(pid)
        let job = try #require(family(of: pid).first { $0.pid != pid })
        kill(pid, SIGKILL)
        try await Task.sleep(for: .milliseconds(200))
        #expect(!isAlive(pid))
        #expect(isAlive(job.pid), "it outlives its shell")
        ledger.reapOrphans()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!isAlive(job.pid))
    }
}
