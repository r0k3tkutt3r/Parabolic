import Darwin
import Foundation

/// The shells that terminal panes run. Each ends with everything started from it, when its pane closes
/// or Parabolic quits; one that a crash leaves behind is ended at the next launch.
@MainActor
public final class Shells {
    private let ledger: ProcessLedger
    private var running: [ProcessLedger.Entry] = []

    init(ledger: ProcessLedger) { self.ledger = ledger }

    /// The user's own shell.
    public nonisolated static var login: String {
        ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
    }

    public func started(_ pid: pid_t) {
        guard let entry = ProcessTree.entry(for: pid) else { return }
        running.append(entry)
        ledger.record(pid)
    }

    /// Also for a shell that exited by itself, which can leave jobs behind.
    public func end(_ pid: pid_t) async {
        guard let shell = running.first(where: { $0.pid == pid }) else { return }
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                ProcessTree.end(under: [shell])
                continuation.resume()
            }
        }
        // Not before: quitting meanwhile has to finish the job.
        running.removeAll { $0 == shell }
        ledger.forget(pid)
    }

    /// Returns once they're gone, because the app may exit right after.
    func endAll() {
        guard !running.isEmpty else { return }
        ProcessTree.end(under: running)
        running.forEach { ledger.forget($0.pid) }
        running = []
    }
}
