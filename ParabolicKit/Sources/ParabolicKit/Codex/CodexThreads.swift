import Foundation

struct ThreadListParams: Encodable {
    /// The exact folder a thread ran in, in any of these spellings.
    let cwd: [String]
    let limit: Int
    let cursor: String?
    let sortKey = "updated_at"
}

struct ThreadListResult: Decodable {
    struct Thread: Decodable {
        let id: String
        let name: String?
        /// Usually the first message.
        let preview: String?
        let updatedAt: TimeInterval?
        /// The program that started the thread.
        let originator: String?
    }
    let data: [Thread]
    let nextCursor: String?
}

struct ThreadReadParams: Encodable {
    let threadId: String
    let includeTurns = true
}

struct ThreadReadResult: Decodable {
    struct Thread: Decodable { let turns: [Turn] }
    struct Turn: Decodable {
        let id: String
        let items: [Item]
        let status: String?
    }
    struct Item: Decodable {
        struct Content: Decodable { let text: String? }
        let type: String
        let id: String
        let text: String?
        let content: [Content]?

        enum CodingKeys: CodingKey { case type, id, text, content }

        /// Other kinds of item use these names for other things.
        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            type = try fields.decode(String.self, forKey: .type)
            id = try fields.decode(String.self, forKey: .id)
            text = try? fields.decode(String.self, forKey: .text)
            content = try? fields.decode([Content].self, forKey: .content)
        }
    }
    let thread: Thread
}

extension CodexAppServer {
    /// The threads of a folder that Parabolic didn't start, newest first.
    func sessions(in folder: URL) async throws -> [EarlierConversation] {
        var found: [EarlierConversation] = []
        var cursor: String?
        repeat {
            let page = try await request("thread/list", ThreadListParams(cwd: Array(Set([folder.path, folder.realPath])).sorted(),
                                                                         limit: CLISessions.limit, cursor: cursor),
                                         as: ThreadListResult.self)
            found += page.data.filter { $0.originator?.hasPrefix("parabolic") != true }.compactMap { thread in
                let title = [thread.name, thread.preview].lazy.compactMap { $0.flatMap(EarlierConversation.title) }.first
                return title.map { EarlierConversation(id: thread.id, title: $0, date: thread.updatedAt.map(Date.init(timeIntervalSince1970:))) }
            }
            cursor = page.nextCursor
        } while cursor != nil && found.count < CLISessions.limit
        return found
    }

    func history(of thread: String) async throws -> [AgentEvent] {
        let turns = try await request("thread/read", ThreadReadParams(threadId: thread), as: ThreadReadResult.self).thread.turns
        return turns.flatMap { turn -> [AgentEvent] in
            var answer = ""
            let messages = turn.items.compactMap { item -> AgentEvent? in
                switch item.type {
                case "userMessage":
                    let text = (item.content ?? []).compactMap(\.text).joined(separator: "\n\n")
                    return text.isEmpty ? nil : .userMessage(id: item.id, text: text)
                case "agentMessage":
                    answer = item.text ?? ""
                    return answer.isEmpty ? nil : .assistantMessage(id: item.id, text: answer)
                default: return nil
                }
            }
            return messages.isEmpty ? [] : messages + [.turnCompleted(TurnSummary(finalText: answer, interrupted: turn.status == "interrupted",
                                                                                 checkpoint: turn.id))]
        }
    }
}
