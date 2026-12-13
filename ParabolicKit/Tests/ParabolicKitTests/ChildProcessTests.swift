import Darwin
import Foundation
import Testing
@testable import ParabolicKit

@Suite struct ChildProcessTests {
    @Test(.timeLimit(.minutes(1))) func exitIsReportedWhileAGrandchildStillHoldsThePipes() async throws {
        let child = try ChildProcess.spawn(
            executable: "/bin/sh",
            arguments: ["-c", "echo one; echo two; /bin/sleep 30 & echo oops >&2; exit 3"],
            environment: [:], directory: try temporaryRoot())
        defer { kill(-child.pid, SIGKILL) }
        let started = ContinuousClock.now
        var lines: [String] = []
        let exit = await child.readUntilExit { lines.append($0) }
        #expect(ContinuousClock.now - started < .seconds(5), "the sleep holding stdout didn't delay the exit")
        #expect(lines == ["one", "two"])
        #expect(exit.status >> 8 == 3)
        #expect(exit.stderr == "oops\n")
    }

    @Test(.timeLimit(.minutes(1))) func outputWrittenRightBeforeExitIsNotLost() async throws {
        let child = try ChildProcess.spawn(
            executable: "/bin/sh", arguments: ["-c", "/usr/bin/yes line | /usr/bin/head -n 20000"],
            environment: [:], directory: try temporaryRoot())
        var count = 0
        let exit = await child.readUntilExit { _ in count += 1 }
        #expect(exit.status == 0)
        #expect(count == 20000)
    }
}
