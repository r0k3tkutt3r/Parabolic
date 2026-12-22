import Darwin
import Foundation
import Testing
@testable import ParabolicKit

@Suite struct LoginEnvironmentTests {
    @Test(.timeLimit(.minutes(1))) func aBackgroundJobHoldingStdoutDoesNotHangTheCapture() throws {
        let started = ContinuousClock.now
        let env = LoginEnvironment.capture(
            shell: "/bin/sh", arguments: ["-c", "/bin/sleep 30 & \(LoginEnvironment.command)"],
            environment: ["FOO": "bar", "PATH": "/usr/bin:/bin"], timeout: .seconds(10))
        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(env?["FOO"] == "bar")
    }

    /// Bash's monitor mode does what fish always does: every job gets a process group of its own.
    @Test(.timeLimit(.minutes(1)), arguments: ["", "sleep 303"])
    func jobsInGroupsOfTheirOwnEndWithTheShell(andThen last: String) throws {
        let jobs = try temporaryRoot().appending(path: "jobs")
        let env = LoginEnvironment.capture(
            shell: "/bin/bash", arguments: ["-c", """
                set -m; sleep 301 & echo $! >> '\(jobs.path)'; nohup sleep 302 >/dev/null 2>&1 & echo $! >> '\(jobs.path)'
                \(LoginEnvironment.command); \(last)
                """],
            environment: ["FOO": "bar", "PATH": "/usr/bin:/bin"], timeout: .seconds(1))
        #expect(env?["FOO"] == (last.isEmpty ? "bar" : nil))
        let started = try String(contentsOf: jobs, encoding: .utf8).split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) }
        #expect(started.count == 2)
        #expect(started.allSatisfy { kill($0, 0) != 0 })
        started.forEach { kill($0, SIGKILL) }
    }

    /// `ssh-agent` and the like, which the captured variables may name.
    @Test(.timeLimit(.minutes(1))) func aDaemonStartedOnPurposeStays() throws {
        let env = LoginEnvironment.capture(
            shell: "/bin/bash", arguments: ["-c", """
                export DAEMON=$(perl -MPOSIX -e 'if (my $p = fork) { print $p } else { POSIX::setsid(); close $_ for *STDIN, *STDOUT, *STDERR; exec "sleep", "300" }')
                sleep 0.2; \(LoginEnvironment.command)
                """],
            environment: ["PATH": "/usr/bin:/bin"], timeout: .seconds(10))
        let daemon = try #require(env?["DAEMON"].flatMap { pid_t($0) })
        #expect(kill(daemon, SIGKILL) == 0)
    }

    @Test(.timeLimit(.minutes(1))) func aShellThatNeverFinishesTimesOut() throws {
        let started = ContinuousClock.now
        let env = LoginEnvironment.capture(shell: "/bin/sh", arguments: ["-c", "/bin/sleep 30"],
                                           environment: [:], timeout: .milliseconds(300))
        #expect(env == nil)
        #expect(ContinuousClock.now - started < .seconds(5))
    }

    @Test func theFallbackPathFindsUserInstalledCLIs() {
        let path = LoginEnvironment.fallbackPATH(current: "/usr/bin:/bin", home: "/Users/me").split(separator: ":")
        #expect(path == ["/Users/me/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"])
        #expect(LoginEnvironment.fallbackPATH(current: nil, home: "/h").hasSuffix(":/usr/bin:/bin:/usr/sbin:/sbin"))
        #expect(LoginEnvironment.fallbackPATH(current: "/opt/homebrew/bin", home: "/h")
                == "/h/.local/bin:/opt/homebrew/bin:/usr/local/bin")
    }
}
