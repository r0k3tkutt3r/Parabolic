import Foundation
import Testing
@testable import ParabolicKit

@Suite struct ClaudeApprovalTests {
    static let fixtures = ["approval-allow-once.jsonl", "approval-allow-session.jsonl", "approval-deny.jsonl",
                           "approval-interrupt.jsonl", "steer-after-result.jsonl"]

    @Test func allowOnceFixtureRaisesOneApproval() throws {
        let events = try Fixture.claudeEvents("approval-allow-once.jsonl")
        #expect(events.filter { !isDelta($0) }.map(label) == [
            "status working",
            "session b559ad7a-58ea-466f-862b-af009378c443 claude-haiku-5-5",
            "tool toolu_012V1CbLBXFnP7kPtcwbtjwG Bash touch once.txt",
            "approval 63af17e0-d5a9-472b-ab60-514139c21654 Bash touch once.txt",
            "toolFinished toolu_012V1CbLBXFnP7kPtcwbtjwG error=false",
            "message msg_011ChzGxX5ZZoczkLZdaGm5K:0 done",
            "turnCompleted interrupted=false done",
            "status idle",
        ])
        #expect(approvals(events).first?.detail == "Create empty file once.txt in working directory")
    }

    @Test func allowForSessionFixturePromptsOnlyTheFirstTime() throws {
        let events = try Fixture.claudeEvents("approval-allow-session.jsonl")
        #expect(approvals(events).map(\.id.raw) == ["28406c1a-cffa-416e-ab01-32c98aba6443"])
        #expect(events.filter { !isDelta($0) }.map(label).suffix(6) == [
            "status working",
            "tool toolu_01Fzm3zoqMhiuafYDemSmM9n Bash touch again.txt",
            "toolFinished toolu_01Fzm3zoqMhiuafYDemSmM9n error=false",
            "message msg_011ChzH5TWhNsE1iWQtYZubV:0 done",
            "turnCompleted interrupted=false done",
            "status idle",
        ])
    }

    @Test func denyFixtureFailsTheToolAndTheTurnCarriesOn() throws {
        let events = try Fixture.claudeEvents("approval-deny.jsonl")
        #expect(events.filter { !isDelta($0) }.map(label) == [
            "status working",
            "session 4ed6c3d8-4fb7-4b7e-ab0c-46b98f0f4b5e claude-haiku-5-5",
            "tool toolu_01J4q3MF9WLiGF5uazL3A3FV Bash touch denied.txt",
            "approval 3e2ceeaf-de75-4a2c-83da-d5518f4c4879 Bash touch denied.txt",
            "toolFinished toolu_01J4q3MF9WLiGF5uazL3A3FV error=true",
            "message msg_011ChzGy4ipfnQSyRJzQhbfb:0 denied",
            "turnCompleted interrupted=false denied",
            "status idle",
        ])
    }

    @Test func interruptWhilePendingLapsesTheApproval() throws {
        let events = try Fixture.claudeEvents("approval-interrupt.jsonl")
        #expect(events.filter { !isDelta($0) }.map(label) == [
            "status working",
            "session e499d4e1-8cac-4560-a641-b3993efa9fce claude-haiku-5-5",
            "tool toolu_014DVFGdtT7J3Q38m6XBCLin Bash touch pending.txt",
            "approval 0a5d2770-d80e-4d1d-b287-e3eb9580861a Bash touch pending.txt",
            "approvalResolved 0a5d2770-d80e-4d1d-b287-e3eb9580861a expired",
            "toolFinished toolu_014DVFGdtT7J3Q38m6XBCLin error=true",
            "turnCompleted interrupted=true ",
            "status idle",
            "status working",
            "message msg_011ChzGyH7T2doDU45SwM1Vf:0 ok",
            "turnCompleted interrupted=false ok",
            "status idle",
        ])
    }

    @Test func aMessageSentAsATurnEndsReopensTheNextTurn() throws {
        let events = try Fixture.claudeEvents("steer-after-result.jsonl")
        #expect(events.filter { !isDelta($0) }.map(label) == [
            "status working",
            "session 68764bbc-fbc6-4720-8f65-eca54070bda7 claude-haiku-5-5",
            "message msg_011ChzGyQRjvE8wxVgbh5BKo:0 one",
            "turnCompleted interrupted=false one",
            "status idle",
            "status working",
            "message msg_011ChzGyTivmNMK4x2ok37TX:0 two",
            "turnCompleted interrupted=false two",
            "status idle",
        ])
    }

    @Test func approvalFixturesHaveNoUnknownEvents() throws {
        for name in Self.fixtures {
            let unknown = try Fixture.claudeEvents(name).filter { if case .unknown = $0 { true } else { false } }
            #expect(unknown.isEmpty, "\(name): \(unknown.map(label))")
        }
    }

    /// Synthetic: no capture has produced an inbound subtype other than can_use_tool.
    static let hookCallback = #"{"type":"control_request","request_id":"hk-1","request":{"subtype":"hook_callback","callback_id":"c1"}}"#

    @Test func anUnknownControlRequestIsKeptAsUnknown() {
        var parser = ClaudeEventParser()
        #expect(parser.parse(line: Self.hookCallback).map(label) == ["unknown control_request/hook_callback"])
    }

    @Test func detailShowsTheFullCommandWhenTheSummaryCutsItShort() {
        var parser = ClaudeEventParser()
        let line = #"{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"Bash","display_name":"Bash","input":{"command":"set -e\nmake build"},"description":"Build it"}}"#
        let approval = approvals(parser.parse(line: line)).first
        #expect(approval?.summary == "set -e")
        #expect(approval?.detail == "Build it\n\nset -e\nmake build")
    }

    // MARK: Answering

    @Test func allowOnceEchoesTheInput() throws {
        var control = try Self.control(after: "approval-allow-once.jsonl")
        let reply = control.answer(ApprovalID("63af17e0-d5a9-472b-ab60-514139c21654"), .allowOnce)
        #expect(reply == json("""
            {"type":"control_response","response":{"subtype":"success","request_id":"63af17e0-d5a9-472b-ab60-514139c21654",
             "response":{"behavior":"allow","updatedInput":{"command":"touch once.txt","description":"Create empty file once.txt in working directory"}}}}
            """))
    }

    @Test func allowForSessionScopesTheSuggestedRulesToTheSession() throws {
        var control = try Self.control(after: "approval-allow-once.jsonl")
        let reply = control.answer(ApprovalID("63af17e0-d5a9-472b-ab60-514139c21654"), .allowForSession)
        #expect(reply == json("""
            {"type":"control_response","response":{"subtype":"success","request_id":"63af17e0-d5a9-472b-ab60-514139c21654",
             "response":{"behavior":"allow","updatedInput":{"command":"touch once.txt","description":"Create empty file once.txt in working directory"},
              "updatedPermissions":[
                {"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"touch once.txt"}],"behavior":"allow","destination":"session"},
                {"type":"addDirectories","directories":["/Users/me/scratch"],"destination":"session"}]}}}
            """))
    }

    @Test func denyTellsTheModelTheUserSaidNo() throws {
        var control = try Self.control(after: "approval-deny.jsonl")
        let reply = control.answer(ApprovalID("3e2ceeaf-de75-4a2c-83da-d5518f4c4879"), .deny)
        #expect(reply == json("""
            {"type":"control_response","response":{"subtype":"success","request_id":"3e2ceeaf-de75-4a2c-83da-d5518f4c4879",
             "response":{"behavior":"deny","message":"The user denied this action."}}}
            """))
    }

    @Test func eachRequestIsAnsweredOnce() throws {
        var control = try Self.control(after: "approval-deny.jsonl")
        let id = ApprovalID("3e2ceeaf-de75-4a2c-83da-d5518f4c4879")
        #expect(control.answer(id, .deny) != nil)
        #expect(control.answer(id, .deny) == nil)
        #expect(control.answer(ApprovalID("never-asked"), .allowOnce) == nil)
    }

    @Test func aCancelledRequestCanNoLongerBeAnswered() throws {
        var control = try Self.control(after: "approval-interrupt.jsonl")
        #expect(control.answer(ApprovalID("0a5d2770-d80e-4d1d-b287-e3eb9580861a"), .allowOnce) == nil)
    }

    @Test func anUnknownControlRequestGetsAnErrorReplyAtOnce() throws {
        var control = ClaudeControl()
        let reply = control.receive(try #require(ClaudeLine(json: Self.hookCallback)))
        #expect(reply == json("""
            {"type":"control_response","response":{"subtype":"error","request_id":"hk-1","error":"Parabolic does not handle control request hook_callback"}}
            """))
        #expect(control.receive(try #require(ClaudeLine(json: #"{"type":"user","message":{"content":"hi"}}"#))) == nil)
    }

    @Test func wholeNumbersInTheEchoedInputStayIntegers() throws {
        var control = ClaudeControl()
        let line = #"{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"sleep 1","timeout":120000}}}"#
        _ = control.receive(ClaudeLine(json: line)!)
        let reply = control.answer(ApprovalID("r1"), .allowOnce)
        let data = try ClaudeControl.encode(try #require(reply))
        #expect(String(decoding: data, as: UTF8.self).contains(#""timeout":120000"#))
    }

    private static func control(after fixture: String) throws -> ClaudeControl {
        var control = ClaudeControl()
        for line in try Fixture.lines(fixture) {
            if let decoded = ClaudeLine(json: line) { #expect(control.receive(decoded) == nil) }
        }
        return control
    }
}

private func approvals(_ events: [AgentEvent]) -> [Approval] {
    events.compactMap { if case .approvalRequested(let a) = $0 { a } else { nil } }
}

private func json(_ text: String) -> JSONValue? {
    try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
}
