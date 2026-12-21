import Foundation
import Testing
@testable import ParabolicKit

/// What "allow for session" promises, against what each harness then does.
@Suite struct GrantTests {
    // MARK: Claude

    @Test func noSuggestionsOfferNoSessionChoice() throws {
        let (approval, reply) = try Self.claude(suggestions: "[]", .allowForSession)
        #expect(approval.grant == nil)
        #expect(!approval.offersSession)
        #expect(reply?["updatedPermissions"] == nil)
    }

    @Test func aModeSwitchAloneOffersNoSessionChoice() throws {
        let (approval, reply) = try Self.claude(
            suggestions: #"[{"type":"setMode","mode":"acceptEdits","destination":"session"}]"#, .allowForSession)
        #expect(approval.grant == nil)
        #expect(reply?["updatedPermissions"] == nil)
    }

    @Test(arguments: [
        #"[{"type":"replaceRules","rules":[{"toolName":"Bash"}],"behavior":"allow"}]"#,
        #"[{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"rm x"}],"behavior":"deny"}]"#,
        #"[{"type":"addRules","rules":[],"behavior":"allow"}]"#,
        #"[{"type":"addRules","rules":[{"ruleContent":"ls"}],"behavior":"allow"}]"#,
        #"[{"type":"addDirectories","directories":[]}]"#,
    ])
    func aSuggestionWeCannotDescribeIsNeverSent(suggestions: String) throws {
        let (approval, reply) = try Self.claude(suggestions: suggestions, .allowForSession)
        #expect(approval.grant == nil)
        #expect(reply?["updatedPermissions"] == nil)
    }

    @Test func aNarrowRuleIsNamedAndSentAsIs() throws {
        let (approval, reply) = try Self.claude(suggestions: """
            [{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"swift test:*"}],"behavior":"allow","destination":"localSettings"},
             {"type":"setMode","mode":"acceptEdits","destination":"session"}]
            """, .allowForSession)
        #expect(approval.grant == Grant([.rule(tool: "Bash", pattern: "swift test:*")]))
        #expect(approval.grant?.isBroad == false)
        #expect(approval.grant?.words == "Bash commands starting with “swift test”, until Parabolic restarts this agent")
        let sent = #"[{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"swift test:*"}],"behavior":"allow","destination":"session"}]"#
        #expect(reply?["updatedPermissions"] == (try JSONDecoder().decode(JSONValue.self, from: Data(sent.utf8))))
    }

    @Test(arguments: [("swift test *", "Bash commands starting with “swift test”"),
                      ("git * --dry-run", "Bash commands matching “git * --dry-run”"),
                      ("touch a.txt", "The command “touch a.txt”")])
    func aBashPatternReadsAsWhatItMatches(pattern: String, words: String) {
        #expect(Grant([.rule(tool: "Bash", pattern: pattern)]).words == words + ", until Parabolic restarts this agent")
    }

    @Test(arguments: [#"{"toolName":"WebSearch"}"#, #"{"toolName":"WebSearch","ruleContent":"*"}"#])
    func aWholeToolGrantReadsAsBroad(rule: String) throws {
        let (approval, reply) = try Self.claude(
            suggestions: #"[{"type":"addRules","rules":[\#(rule)],"behavior":"allow"}]"#, .allowForSession)
        #expect(approval.grant == Grant([.tool("WebSearch")]))
        #expect(approval.grant?.isBroad == true)
        #expect(approval.grant?.words == "Every use of WebSearch, until Parabolic restarts this agent")
        #expect(reply?["updatedPermissions"] != nil)
    }

    @Test func theCapturedRequestGrantsItsCommandAndItsFolder() throws {
        let events = try Fixture.claudeEvents("approval-allow-once.jsonl")
        let approval = try #require(Self.approvals(events).first)
        #expect(approval.grant == Grant([.rule(tool: "Bash", pattern: "touch once.txt"), .folder("/Users/me/scratch")]))
        #expect(approval.grant?.isBroad == true, "a folder is more than the command asked about")
        #expect(approval.grant?.words ==
                "The command “touch once.txt” and access to the folder “/Users/me/scratch”, until Parabolic restarts this agent")
        #expect(approval.request == "touch once.txt")
        #expect(approval.note == "Create empty file once.txt in working directory")
    }

    // MARK: Codex

    @Test func aCodexCommandGrantsThatCommandForTheCodexSession() throws {
        let approval = try Self.codex("item/commandExecution/requestApproval",
                                      #""itemId":"e","command":"/bin/zsh -lc 'touch x'""#)
        #expect(approval.grant == Grant([.sameCommand], lasts: .codexSession))
        #expect(approval.grant?.words == "This same command in this folder, until this agent's Codex session ends")
        #expect(approval.grant?.isBroad == false)
    }

    @Test func aCodexNetworkRequestGrantsTheHost() throws {
        let approval = try Self.codex("item/commandExecution/requestApproval",
                                      #""itemId":"e","networkApprovalContext":{"host":"example.com","protocol":"https"}"#)
        #expect(approval.summary == "Connect to example.com")
        #expect(approval.note == "Needs network access to example.com")
        #expect(approval.grant == Grant([.host("example.com")], lasts: .codexSession))
    }

    @Test func aCodexFileChangeGrantsItsFilesUnlessItAsksForAFolder() throws {
        let files = try Self.codex("item/fileChange/requestApproval", #""itemId":"e","grantRoot":null"#)
        #expect(files.grant == Grant([.sameFiles], lasts: .codexSession))
        let folder = try Self.codex("item/fileChange/requestApproval", #""itemId":"e","grantRoot":"/w/out""#)
        #expect(folder.grant == Grant([.folder("/w/out")], lasts: .codexSession))
        #expect(folder.grant?.isBroad == true)
    }

    @Test func aCodexMCPToolGrantsEveryUseUntilTheAgentRestarts() throws {
        let approval = try Self.codex("mcpServer/elicitation/request", """
            "serverName":"parabolic","_meta":{"codex_approval_kind":"mcp_tool_call","tool_name":"spawn_agent","tool_params":{}}
            """)
        #expect(approval.grant == Grant([.tool("Spawn agent")]))
        #expect(approval.grant?.words == "Every use of Spawn agent, until Parabolic restarts this agent")
        #expect(approval.grant?.isBroad == true)
    }

    // MARK: The record

    @Test func aGrantAndItsNoteSurviveTheLog() throws {
        let approval = Approval(id: ApprovalID("a"), tool: "Bash", summary: "ls", note: "List files",
                                grant: Grant([.rule(tool: "Bash", pattern: "ls")]))
        let decoded = try JSONDecoder().decode(Approval.self, from: JSONEncoder().encode(approval))
        #expect(decoded == approval)
    }

    @Test func aRequestLoggedBeforeGrantsStillDecodes() throws {
        let old = #"{"id":{"raw":"a"},"tool":"Bash","summary":"ls","detail":"List files"}"#
        let approval = try JSONDecoder().decode(Approval.self, from: Data(old.utf8))
        #expect(approval.grant == nil)
        #expect(approval.note == nil)
        #expect(approval.request == "ls\n\nList files", "old logs kept the description where the command goes")
    }

    @Test func theRequestIsTheWholeCommandWithoutRepeatingItsFirstLine() {
        let long = Approval(id: ApprovalID("a"), tool: "Bash", summary: "set -e", detail: "set -e\nmake build")
        #expect(long.request == "set -e\nmake build")
        let cut = Approval(id: ApprovalID("b"), tool: "Bash", summary: "echo abc…", detail: "echo abcdef")
        #expect(cut.request == "echo abcdef")
        let fields = Approval(id: ApprovalID("c"), tool: "docs: Search", summary: #"{"q":"a"}"#, detail: "q: a")
        #expect(fields.request == "q: a")
    }

    @Test func theWaitingLineIsAboutThisRequest() {
        func line(_ tool: String) -> String { Approval(id: ApprovalID("a"), tool: tool, summary: "x").waitingLine }
        #expect(line("Bash") == "This command waits for your answer.")
        #expect(line("Edit") == "This change waits for your answer.")
        #expect(line("Spawn agent") == "This request waits for your answer.")
    }

    @Test func everyQuestionIsRecordedWithItsAnswer() {
        let question = Question(id: ApprovalID("q"), items: [
            .init(id: "a", header: "Color", prompt: "Which color?", options: []),
            .init(id: "b", header: "Sizes", prompt: "Which sizes?", options: [], multiSelect: true),
            .init(id: "c", header: "Note", prompt: "Anything else?", options: []),
        ])
        #expect(question.answered(["a": ["Red"], "b": ["S", "M"]]).map(\.answer) == ["Red", "S, M", nil])
        #expect(question.answered([:]).map(\.prompt) == ["Which color?", "Which sizes?", "Anything else?"])
    }

    // MARK: -

    /// The card a Claude request raises, and the permission reply the same request gets.
    private static func claude(suggestions: String, _ decision: ApprovalDecision) throws -> (Approval, JSONValue?) {
        let line = """
            {"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"Bash",\
            "input":{"command":"swift test"},"permission_suggestions":\(suggestions.replacing("\n", with: ""))}}
            """
        var parser = ClaudeEventParser()
        let approval = try #require(approvals(parser.parse(line: line)).first)
        var control = ClaudeControl()
        _ = control.receive(try #require(ClaudeLine(json: line)))
        return (approval, control.answer(approval.id, decision)?["response"]?["response"])
    }

    private static func codex(_ method: String, _ params: String) throws -> Approval {
        var parser = CodexEventParser()
        let line = try #require(CodexLine(#"{"method":"\#(method)","id":1,"params":{"threadId":"t","turnId":"u",\#(params)}}"#))
        return try #require(approvals(parser.parse(line)).first)
    }

    private static func approvals(_ events: [AgentEvent]) -> [Approval] {
        events.compactMap { if case .approvalRequested(let a) = $0 { a } else { nil } }
    }
}
