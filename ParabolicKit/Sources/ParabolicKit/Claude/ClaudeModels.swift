import Darwin
import Foundation

/// Claude's model list, from the CLI's answer to an `initialize` control request: the same list
/// its own model picker shows. No turn runs, so asking costs nothing.
enum ClaudeModels {
    static func load(ledger: ProcessLedger) async throws -> [ModelOption] {
        try await ClaudeInitialization.load(in: FileManager.default.homeDirectoryForCurrentUser,
                                            ledger: ledger, parse: parse) ?? []
    }

    /// The models in an `initialize` control response line, or nil for any other line. The CLI
    /// lists a "default" alias first; it becomes the Default badge on the model it resolves to.
    static func parse(_ line: String) -> [ModelOption]? {
        guard let models = ClaudeInitialization.decode(line)?.models else { return nil }
        let defaultModel = models.first { $0.value == "default" }?.resolvedModel
        var badged = false
        return models.filter { $0.value != "default" }.map { model in
            let isDefault = !badged && model.overflow != true && model.resolvedModel == defaultModel
            if isDefault { badged = true }
            return ModelOption(id: model.value, displayName: model.displayName, detail: model.description,
                               isDefault: isDefault, isOverflow: model.overflow == true,
                               efforts: model.supportedEffortLevels ?? [],
                               supportsFastMode: model.supportsFastMode == true)
        }
    }
}

/// The account's limits without an agent, from a CLI that runs no turn, so asking costs nothing.
enum ClaudeLimits {
    static func load(ledger: ProcessLedger) async throws -> [RateLimitWindow] {
        var control = ClaudeControl()
        return try await ClaudeInitialization.load(in: FileManager.default.homeDirectoryForCurrentUser, ledger: ledger,
                                                   request: control.usageRequest(), parse: parse) ?? []
    }

    static func parse(_ line: String) -> [RateLimitWindow]? {
        guard let response = ClaudeLine(json: line)?.response,
              response.requestID.hasPrefix(ClaudeControl.usageRequestPrefix) else { return nil }
        return ClaudeEventParser.windows(response.body?.rateLimits ?? [:])
    }
}

enum ClaudeInitialization {
    static let initialize = ClaudeControl.request(id: "parabolic-initialize", ["subtype": "initialize"])

    static func decode(_ line: String) -> Envelope.Body? {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: Data(line.utf8)),
              envelope.type == "control_response" else { return nil }
        return envelope.response.response
    }

    struct Envelope: Decodable {
        let type: String
        let response: Response

        struct Response: Decodable { let response: Body? }

        struct Body: Decodable {
            let models: [Model]?
            let commands: [Command]?
        }

        struct Command: Decodable {
            let name: String
            let description: String?
        }

        struct Model: Decodable {
            let value: String
            let resolvedModel: String?
            let displayName: String
            let description: String?
            let overflow: Bool?
            let supportedEffortLevels: [String]?
            let supportsFastMode: Bool?
        }
    }

    static func load<Value>(in folder: URL, ledger: ProcessLedger, settings: [String] = [],
                            request: JSONValue = initialize, parse: (String) -> Value?) async throws -> Value? {
        guard let executable = LoginEnvironment.which("claude") else { throw ClaudeHarness.Failure.cliNotFound }
        let child = try ChildProcess.spawn(
            executable: executable,
            arguments: ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"] + settings,
            environment: LoginEnvironment.variables, directory: folder)
        ledger.record(child.pid)
        defer { ledger.forget(child.pid) }
        try child.stdin.write(contentsOf: ClaudeControl.encode(request) + [0x0A])
        let watchdog = Task {
            try await Task.sleep(for: .seconds(20))
            child.signalGroup(SIGKILL)
        }
        var result: Value?
        _ = await child.readUntilExit { line in
            guard result == nil, let parsed = parse(line) else { return }
            result = parsed
            child.signalGroup(SIGTERM)
        }
        watchdog.cancel()
        return result
    }
}
