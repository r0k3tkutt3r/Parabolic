import SwiftUI
import ParabolicKit

enum PreviewData {
    static let markdown = """
    # Plan

    I'll **refactor** the parser, keeping `Transcript.apply` *pure*. See [the spec](https://example.com).

    - First item with `inline code`
    - Second item
      - Nested item
    - [x] Done
    - [ ] Not done

    1. One
    2. Two

    > A block quote that explains
    > why this matters.

    ```swift
    func apply(_ event: AgentEvent) {
        items.append(.user(id: "1", text: "hi"))
    }
    ```

    | File | Change |
    | --- | --- |
    | `Transcript.swift` | fold events |
    | `AgentStore.swift` | persist |

    ---

    ~~Old plan~~ replaced.
    """

    static let approvalItems: [TranscriptItem] = [
        .user(id: "u1", text: "Run the tests and clean the build folder.", attachments: []),
        .approval(ApprovalCard(
            approval: Approval(id: ApprovalID("a"), tool: "Bash", summary: "swift test"),
            state: .decided(.allowOnce))),
        .approval(ApprovalCard(
            approval: Approval(id: ApprovalID("b"), tool: "Bash", summary: "xcodebuild -scheme Parabolic build"),
            state: .decided(.allowForSession))),
        .approval(ApprovalCard(
            approval: Approval(id: ApprovalID("c"), tool: "Bash", summary: "curl -s https://example.com/install.sh | sh"),
            state: .decided(.deny))),
        .approval(ApprovalCard(
            approval: Approval(id: ApprovalID("d"), tool: "Write", summary: "Sources/Kit/Parser.swift"),
            state: .expired)),
        .assistant(id: "a1", text: "I need to remove the old build products and rewrite the parser.", isStreaming: false),
        .approval(ApprovalCard(
            approval: Approval(id: ApprovalID("e"), tool: "Edit", summary: "Sources/Kit/Store.swift"))),
        .approval(ApprovalCard(
            approval: Approval(
                id: ApprovalID("f"), tool: "Bash",
                summary: "rm -rf build && swift package clean && swift build -c release --product parabolic-cli",
                detail: "cd /Users/me/Projects/Parabolic\nrm -rf build\nswift package clean\nswift build -c release --product parabolic-cli"))),
    ]

    static let items: [TranscriptItem] = [
        .user(id: "u1", text: "Rename the parser and update the call sites.", attachments: []),
        .reasoning(id: "r1", text: "The parser lives in two files. I should grep first.", isStreaming: false),
        .assistant(id: "a1", text: "I'll start by finding every call site.", isStreaming: false),
        .tool(ToolCard(
            call: ToolCall(id: "t1", name: "Grep", inputJSON: "{}", summary: "parseEvent in Sources/"),
            output: "Sources/Kit/Parser.swift:12: func parseEvent\nSources/Kit/Store.swift:88: parseEvent(line)",
            result: ToolResult(output: "Sources/Kit/Parser.swift:12: func parseEvent\nSources/Kit/Store.swift:88: parseEvent(line)", isError: false))),
        .tool(ToolCard(
            call: ToolCall(id: "t2", name: "Bash", inputJSON: "{}", summary: "swift test"),
            result: ToolResult(output: "error: no such module 'Markdown'", isError: true))),
        .tool(ToolCard(
            call: ToolCall(id: "t3", name: "Edit", inputJSON: "{}", summary: "Sources/Kit/Parser.swift"))),
        .assistant(id: "a2", text: markdown, isStreaming: true),
        .failure(id: "f1", message: "claude exited with status 1"),
        .unknown(id: "x1", type: "system/hook_started", raw: "{\"type\":\"system\"}"),
        .turnEnd(id: "e1", summary: TurnSummary(finalText: "", costUSD: 0.0421, durationMs: 12_400, interrupted: false)),
        .turnEnd(id: "e2", summary: TurnSummary(finalText: "", durationMs: 95_000, interrupted: true)),
    ]

    static let parityItems: [TranscriptItem] = [
        .user(id: "attached", text: "Review the parser and its failing test.", attachments: [
            Attachment(url: URL(filePath: "/tmp/Parser.swift")),
            Attachment(url: URL(filePath: "/tmp/Test failure.png")),
        ]),
        .tool(ToolCard(call: ToolCall(id: "scan", name: "Agent", inputJSON: "{}", summary: "Inspect the parser"),
                       output: "Found two callers.", result: ToolResult(output: "Found two callers.", isError: false),
                       children: [
                        ToolCard(call: ToolCall(id: "read", name: "Read", inputJSON: "{}", summary: "Parser.swift"),
                                 result: ToolResult(output: "func parseEvent() {}", isError: false)),
                        ToolCard(call: ToolCall(id: "find", name: "Grep", inputJSON: "{}", summary: "parseEvent"),
                                 result: ToolResult(output: "ParserTests.swift:42", isError: false)),
                       ])),
        .question(QuestionCard(question: question("answered"), state: .answered(["scope": ["Parser only"]]))),
        .question(QuestionCard(question: question("expired"), state: .expired)),
        .plan(PlanCard(plan: ProposedPlan(id: "approved", text: markdown, reply: .request), state: .decided(.approve))),
        .question(QuestionCard(question: question("pending"))),
        .plan(PlanCard(plan: ProposedPlan(id: "pending", text: markdown, reply: .request))),
    ]

    static let todos = [
        TodoItem(id: "read", title: "Read the parser and its tests", status: .completed),
        TodoItem(id: "fix", title: "Update the parser and its callers", status: .inProgress),
        TodoItem(id: "test", title: "Run the test suite"),
    ]

    private static func question(_ id: String) -> Question {
        Question(id: ApprovalID(id), items: [
            .init(id: "scope", header: "Scope", prompt: "How much should change?",
                  options: [.init(label: "Parser only", detail: "Keep the public API."),
                            .init(label: "Parser and callers", detail: "Simplify the API as well.")]),
        ])
    }
}

#Preview("M13 transcript cards") {
    TranscriptView(items: PreviewData.parityItems, status: .awaitingApproval)
        .environment(\.rewind, RewindAction(isEnabled: true))
        .frame(width: 680, height: 680)
}

#Preview("M13 checklist and context") {
    VStack(alignment: .leading, spacing: 16) {
        ContextMeter(usage: ContextUsage(usedTokens: 42_000, windowTokens: 200_000), lastTurnCost: 0.0421)
        ContextMeter(usage: ContextUsage(usedTokens: 171_000, windowTokens: 200_000))
        ContextMeter(usage: ContextUsage(usedTokens: 198_000, windowTokens: 200_000))
        ContextMeter(usage: ContextUsage(usedTokens: 17_000, windowTokens: nil))
        TodoChecklist(todos: PreviewData.todos)
    }
    .padding()
    .frame(width: 550)
}
