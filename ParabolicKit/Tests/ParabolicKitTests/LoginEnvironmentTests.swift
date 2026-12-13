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
