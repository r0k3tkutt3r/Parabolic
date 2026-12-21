import Foundation

/// Why a turn failed, in terms a person can act on.
public struct FailureDiagnosis: Equatable, Sendable {
    public enum Cause: Equatable, Sendable {
        case cliNotFound, signInRejected, network, serviceBusy, interrupted, couldNotResume, exited, unknown
    }

    public let cause: Cause
    public let title: String
    /// One plain line on what happened.
    public let explanation: String
    /// What to do about it.
    public let nextStep: String

    /// Reads the text the harnesses and the store put in a failed turn's row. Anything it doesn't
    /// recognize is `.unknown`, so the row still offers the raw text.
    public static func diagnose(_ message: String) -> FailureDiagnosis {
        let text = message.lowercased()
        if let command = Self.missingCLI(in: message) {
            return FailureDiagnosis(cause: .cliNotFound, title: "Can't find the \(command) CLI",
                                    explanation: "Parabolic starts it from your login shell, which didn't have it.",
                                    nextStep: "Install \(command), or add its folder to PATH in your shell profile, then send again.")
        }
        if text.hasPrefix("couldn't resume the earlier") {
            return FailureDiagnosis(cause: .couldNotResume, title: "Couldn't restore the earlier conversation",
                                    explanation: "The agent's CLI no longer has the session this chat continues.",
                                    nextStep: "Send your message again. It starts a new conversation without that history.")
        }
        if text.contains("stopped during this turn") || text.hasPrefix("interrupted:") {
            return FailureDiagnosis(cause: .interrupted, title: "The turn was cut off",
                                    explanation: "The agent stopped before it finished, so some work may be half done.",
                                    nextStep: "Check what changed, then edit and resend, or send a new message.")
        }
        if text.contains(any: ["invalid api key", "run /login", "not logged in", "unauthorized", "authentication_error",
                               "authentication failed", "oauth token", "token has expired"]) {
            return FailureDiagnosis(cause: .signInRejected, title: "Sign-in was rejected",
                                    explanation: "The service didn't accept this account's credentials.",
                                    nextStep: "Sign in again in a terminal (claude, then /login, or codex login), then send again.")
        }
        if text.contains(any: ["429 too many requests", "too many requests", "overloaded"]) {
            return FailureDiagnosis(cause: .serviceBusy, title: "The service is busy",
                                    explanation: "It turned the request away for now, even after retrying.",
                                    nextStep: "Wait a minute, then edit and resend.")
        }
        if text.contains(any: ["unable to connect", "econnrefused", "econnreset", "enotfound", "etimedout", "timed out",
                               "fetch failed", "network", "offline", "stream disconnected", "connection refused",
                               "connection reset", "connection closed"]) {
            return FailureDiagnosis(cause: .network, title: "Couldn't reach the service",
                                    explanation: "The connection dropped or never opened.",
                                    nextStep: "Check your network, then edit and resend.")
        }
        if let exit = Self.exit(in: message) {
            return FailureDiagnosis(cause: .exited, title: "The agent's CLI quit",
                                    explanation: "It exited with \(exit), before the turn was done.",
                                    nextStep: "Open the details for its error output, then send again.")
        }
        return FailureDiagnosis(cause: .unknown, title: "Turn failed",
                                explanation: message.split(separator: "\n").first.map(String.init) ?? "",
                                nextStep: "Open the details for the full message.")
    }

    /// The command from "Couldn't find the `claude` CLI on your login shell's PATH."
    private static func missingCLI(in message: String) -> String? {
        message.firstMatch(of: /Couldn't find the `([^`]+)` CLI/).map { String($0.output.1) }
    }

    /// "status 1" or "signal 9" from "Claude exited (status 1)" and "Codex app-server exited (signal 9)".
    private static func exit(in message: String) -> String? {
        message.firstMatch(of: /exited \((status|signal) (\d+)\)/).map { "\($0.output.1) \($0.output.2)" }
    }
}

private extension String {
    func contains(any needles: [String]) -> Bool { needles.contains { contains($0) } }
}
