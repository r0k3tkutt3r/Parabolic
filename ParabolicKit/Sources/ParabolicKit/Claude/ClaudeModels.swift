import Darwin
import Foundation

/// Claude's model list, from the CLI's answer to an `initialize` control request: the same list
/// its own model picker shows. No turn runs, so asking costs nothing.
enum ClaudeModels {
    static let requestID = "parabolic-models"

    static func load(ledger: ProcessLedger) async throws -> [ModelOption] {
        guard let executable = LoginEnvironment.which("claude") else { throw ClaudeHarness.Failure.cliNotFound }
        let child = try ChildProcess.spawn(
            executable: executable,
            arguments: ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"],
            environment: LoginEnvironment.variables, directory: FileManager.default.homeDirectoryForCurrentUser)
        ledger.record(child.pid)
        defer { ledger.forget(child.pid) }
        let request = #"{"type":"control_request","request_id":"\#(requestID)","request":{"subtype":"initialize"}}"#
        try child.stdin.write(contentsOf: Data((request + "\n").utf8))
        let watchdog = Task {
            try await Task.sleep(for: .seconds(20))
            child.signalGroup(SIGKILL)
        }
        var options: [ModelOption]?
        _ = await child.readUntilExit { line in
            guard options == nil, let parsed = parse(line) else { return }
            options = parsed
            child.signalGroup(SIGTERM)
        }
        watchdog.cancel()
        return options ?? []
    }

    /// The models in an `initialize` control response line, or nil for any other line. The CLI
    /// lists a "default" alias first; it becomes the Default badge on the model it resolves to.
    static func parse(_ line: String) -> [ModelOption]? {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: Data(line.utf8)),
              envelope.type == "control_response", let models = envelope.response.response?.models
        else { return nil }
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

    private struct Envelope: Decodable {
        let type: String
        let response: Response

        struct Response: Decodable { let response: Body? }

        struct Body: Decodable { let models: [Model]? }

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
}
