import Testing
@testable import ParabolicKit

/// Fed the strings the harnesses and the store really put in a failed turn's row.
@Suite struct FailureDiagnosisTests {
    @Test func aMissingCLIIsNamed() {
        for failure in [ClaudeHarness.Failure.cliNotFound.description, "Couldn't find the `codex` CLI on your login shell's PATH."] {
            let diagnosis = FailureDiagnosis.diagnose(failure)
            #expect(diagnosis.cause == .cliNotFound)
            #expect(diagnosis.title.contains(failure.contains("codex") ? "codex" : "claude"))
            #expect(diagnosis.nextStep.contains("PATH"))
        }
    }

    @Test func aRejectedSignInSaysToSignInAgain() {
        for stderr in ["Invalid API key · Please run /login", "OAuth token has expired", "401 Unauthorized",
                       #"{"type":"authentication_error","message":"invalid x-api-key"}"#] {
            let diagnosis = FailureDiagnosis.diagnose("Claude exited (status 1):\n\(stderr)")
            #expect(diagnosis.cause == .signInRejected, "\(stderr)")
            #expect(diagnosis.nextStep.contains("Sign in"))
        }
    }

    @Test func aDroppedConnectionIsTheNetwork() {
        for stderr in ["API Error: Unable to connect to API (ECONNREFUSED)", "fetch failed", "The request timed out.",
                       "stream disconnected before completion"] {
            #expect(FailureDiagnosis.diagnose("Claude exited (status 1):\n\(stderr)").cause == .network, "\(stderr)")
        }
    }

    @Test func codexRetriesThatRanOutAreTheServiceBeingBusy() {
        let text = "Reconnecting... 1/5\nexceeded retry limit, last status: 429 Too Many Requests"
        #expect(FailureDiagnosis.diagnose(text).cause == .serviceBusy)
    }

    @Test func aTurnCutOffIsInterrupted() {
        for text in ["Claude stopped during this turn.", "Codex stopped during this turn.",
                     "Interrupted: Parabolic quit during this turn."] {
            let diagnosis = FailureDiagnosis.diagnose(text)
            #expect(diagnosis.cause == .interrupted, "\(text)")
            #expect(diagnosis.nextStep.contains("resend"))
        }
    }

    @Test func anExitSaysHowItExited() {
        #expect(FailureDiagnosis.diagnose("Claude exited (status 2)").explanation.contains("status 2"))
        #expect(FailureDiagnosis.diagnose("Codex app-server exited (signal 9):\nKilled").explanation.contains("signal 9"))
        #expect(FailureDiagnosis.diagnose("Claude exited (status 1):\nboom").cause == .exited)
    }

    @Test func aLostSessionSaysTheNextMessageStartsOver() {
        let text = "Couldn't resume the earlier Claude Code conversation. Your next message starts a new one without that history."
        #expect(FailureDiagnosis.diagnose(text).cause == .couldNotResume)
    }

    @Test func anythingElseKeepsItsFirstLine() {
        let diagnosis = FailureDiagnosis.diagnose("Codex rejected turn/start: bad request\nmore")
        #expect(diagnosis.cause == .unknown)
        #expect(diagnosis.explanation == "Codex rejected turn/start: bad request")
    }
}

@Suite struct PromptShapeTests {
    @Test func aShortPromptStaysNarrow() {
        #expect(PromptShape.widthFraction(of: "Why does the second test fail only on CI?") == 0.75)
    }

    @Test func aPasteOrCodeTakesTheWholeColumn() {
        let paste = (1...30).map { "line \($0)" }.joined(separator: "\n")
        #expect(PromptShape.widthFraction(of: paste) == 1)
        #expect(PromptShape.widthFraction(of: "Fix this:\n```swift\nlet x = 1\n```") == 1)
        #expect(PromptShape.widthFraction(of: "see /Users/someone/Projects/App/Sources/Module/Deeply/Nested/File.swift") == 1)
    }
}
