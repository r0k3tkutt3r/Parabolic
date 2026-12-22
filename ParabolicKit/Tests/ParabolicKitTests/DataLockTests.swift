import Foundation
import Testing
@testable import ParabolicKit

@Suite(.timeLimit(.minutes(1))) struct DataLockTests {
    /// A process another test is starting has a copy of every descriptor until its exec.
    private let moment = Duration.seconds(5)

    private func isFree(_ root: URL, patience: Duration = .zero) -> Bool {
        DataLock(root: root, patience: patience) != nil
    }

    @Test func aSecondCopyIsTurnedAwayUntilTheFirstEnds() throws {
        let root = try temporaryRoot()
        var first = DataLock(root: root, patience: .zero)
        #expect(first != nil)
        #expect(!isFree(root))
        #expect(isFree(try temporaryRoot()), "other data is another matter")
        first = nil
        #expect(isFree(root, patience: moment))
    }

    @Test func aCopyThatIsQuittingIsWaitedFor() async throws {
        let root = try temporaryRoot()
        // Another process, as the first copy is.
        let holder = try ChildProcess.spawn(
            executable: "/usr/bin/perl", arguments: ["-e", """
                use Fcntl ':flock'; $| = 1; open(my $f, '>>', $ARGV[0]); flock($f, LOCK_EX); print "held\\n"; sleep 1
                """, root.appending(path: "lock").path],
            environment: [:], directory: root)
        for await _ in PipeReader(holder.stdout).chunks { break }
        #expect(!isFree(root))
        #expect(isFree(root, patience: .seconds(20)))
        _ = await holder.waitForExit()
    }

    @Test func whatACopyStartedDoesntHoldItOpen() throws {
        let root = try temporaryRoot()
        var first = DataLock(root: root, patience: .zero)
        #expect(first != nil)
        // As SwiftTerm starts a shell: only closing on exec keeps the lock from it.
        var pid: pid_t = 0
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup("sleep"), strdup("60"), nil]
        defer { argv.forEach { free($0) } }
        try #require(posix_spawn(&pid, "/bin/sleep", nil, nil, argv, nil) == 0)
        first = nil
        #expect(isFree(root, patience: moment))
        kill(pid, SIGKILL)
        waitpid(pid, nil, 0)
    }
}
