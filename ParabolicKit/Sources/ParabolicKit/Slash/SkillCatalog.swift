import Foundation

public struct SkillOption: Sendable {
    public let name: String
    public let summary: String
}

public enum SkillCatalog {
    public static func options(for defaults: HarnessKind, in folder: URL) async -> [SkillOption] {
        switch defaults {
        case .claude:
            let ledger = ProcessLedger(file: AgentStore.defaultRoot.appending(path: "pids"))
            return (try? await ClaudeInitialization.load(
                in: folder, ledger: ledger,
                settings: ["--no-session-persistence", "--settings", #"{"disableAllHooks":true}"#],
                parse: claudeOptions
            )) ?? []
        case .codex:
            let response = try? await AgentStore.codexServer.request(
                "skills/list", SkillsListParams(cwds: [folder.path]), as: SkillsListResponse.self
            )
            return response?.data.flatMap(\.skills).filter(\.enabled).map {
                SkillOption(name: $0.name, summary: $0.shortDescription ?? $0.description)
            } ?? []
        }
    }

    static func claudeOptions(_ line: String) -> [SkillOption]? {
        ClaudeInitialization.decode(line)?.commands?.map {
            SkillOption(name: $0.name, summary: $0.description ?? "")
        }
    }

    private struct SkillsListParams: Encodable, Sendable {
        let cwds: [String]
    }

    private struct SkillsListResponse: Decodable {
        struct Entry: Decodable {
            let skills: [Skill]
        }

        struct Skill: Decodable {
            let name: String
            let description: String
            let shortDescription: String?
            let enabled: Bool
        }

        let data: [Entry]
    }
}
