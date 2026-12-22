# Parabolic MVP spec

Parabolic is a native macOS ADE (agentic development environment): one window that runs Claude Code and Codex agents side by side. `GOAL.md` is the full vision; this file is the **MVP**: every goal present at its thinnest working depth, in an order where each milestone leaves a runnable app.

Work the milestones in order. Each one is a **tracer bullet**: a thin slice through every layer it touches, runnable end to end, finished only when its completion criterion is met on the real app. Depth comes after the slice works.

## Decisions (settled; build on them)

| Area | Decision | Why |
|---|---|---|
| Language / UI | Swift 6, SwiftUI with AppKit where SwiftUI falls short (`NSViewRepresentable`). Target macOS 26+. | GOAL requires Swift. It also gives `WKWebView` (the agent browser), Liquid Glass materials, `UNUserNotificationCenter`, and Sparkle without bridging. |
| Project | XcodeGen `project.yml` generates the `.xcodeproj` (commit `project.yml`, gitignore the `.xcodeproj`). Logic lives in a local Swift package `ParabolicKit`; the app target is thin UI. | Agents edit YAML and Swift, never pbxproj. `ParabolicKit` builds and tests with `swift test`, no UI. |
| Dependencies | Sparkle 2 (updates), SwiftTerm (terminal emulation, M17). Everything else first-party: `Foundation.Process`, `Network`/sockets, `WebKit`, `UserNotifications`. Markdown via `swift-markdown` (Apple) parsed to our own views. | Every dependency is one more thing to keep alive. |
| Agent processes | Claude: `claude -p --input-format stream-json --output-format stream-json --verbose --include-partial-messages`, one long-lived process per agent. Codex: one `codex app-server` process shared by all Codex agents, one thread per agent. | GOAL requires these two modes. |
| App ↔ agent control | Parabolic runs an **MCP server** (the **bridge**) that both harnesses load. Inter-agent messaging, pane control, browser control all go through it. | One mechanism serves the agent browser, app control, and agent messaging for both harnesses. |
| Approvals | Claude: `--permission-prompt-tool stdio`, the CLI's SDK control protocol (`can_use_tool` control requests answered on stdin; allow-for-session sends the CLI's own suggestions scoped to `session`). Codex: the app-server's approval server requests. | Decided in M2 by experiment: the stdio route needs no socket or shim, and it is what the official Agent SDK uses. The bridge still ships in M8. |
| Steering | A message sent mid-turn goes to the harness at once: Claude folds a mid-turn user line into the running turn (`Fixtures/claude/steer.jsonl`); Codex uses `turn/steer`. | The composer never waits for a turn to end. |
| Persistence | `~/Library/Application Support/Parabolic/`: `workspaces.json`, `usage.json` (the last usage limits seen), and one `sessions/<agent-id>.jsonl` of **normalized events** per agent. The CLIs keep their own transcripts; we store the harness session/thread id to resume. | Plain files, readable in a terminal, no schema migrations. |
| Updates | Sparkle 2, appcast attached to each GitHub release, fed from `https://github.com/<owner>/Parabolic/releases/latest/download/appcast.xml`. | OTA updates with no server to run. |

## Architecture

```
Parabolic.app (SwiftUI)
 ├─ Views: Sidebar · PaneGrid · TranscriptView · Composer · DiffView · BrowserPane · TerminalPane · UsageMeter · Settings
 ├─ ParabolicKit (Swift package, no UI imports)
 │   ├─ Harness        protocol + ClaudeHarness, CodexHarness  →  AsyncStream<AgentEvent>
 │   ├─ AgentEvent     the normalized event model (the only thing views render)
 │   ├─ AgentStore     @Observable registry of agents, panes, status
 │   ├─ SlashTable     canonical command → per-harness action
 │   ├─ OutputFilter   rules that collapse tool-call noise
 │   ├─ ChainRouter    forwards a finished turn from one agent to another
 │   ├─ UsageStore     latest rate-limit windows per harness
 │   ├─ Failover       hands a limited agent's task to the other harness
 │   ├─ Bridge         MCP server over a Unix socket + `parabolic-mcp` stdio shim
 │   └─ Git            read-only `git` shell-outs and unified-diff parser
 └─ AgentBrowser (Swift package target) one WKWebView per agent, hidden or lent to a BrowserPane
```

**The harness boundary is the load-bearing seam.** Everything above `Harness` sees only `AgentEvent`; nothing outside `ClaudeHarness`/`CodexHarness` parses CLI JSON. A feature that needs harness-specific behaviour adds a case to `AgentEvent` or a method to `Harness`, never a harness check in a view.

```swift
protocol Harness: Sendable {
    var kind: HarnessKind { get }                       // .claude, .codex
    func start(_ config: AgentConfig) async throws -> SessionRef   // new or resumed
    func send(_ input: UserInput) async throws          // text + attachments
    func interrupt() async throws
    func respond(to approval: ApprovalID, _ decision: ApprovalDecision) async throws
    func perform(_ action: HarnessAction) async throws  // from SlashTable (compact, clear, model…)
    var events: AsyncStream<AgentEvent> { get }
}

enum AgentEvent: Sendable, Codable {
    case sessionStarted(SessionRef, model: String)
    case userMessage(id: String, text: String)
    case assistantDelta(id: String, text: String)       // streaming text
    case assistantMessage(id: String, text: String)     // final text of one message
    case reasoningDelta(id: String, text: String)
    case toolStarted(ToolCall)                          // id, name, input JSON
    case toolOutput(id: String, chunk: String)
    case toolFinished(id: String, result: ToolResult)   // status, output, isError
    case fileChange(id: String, path: String, diff: String?)
    case approvalRequested(Approval)                    // id, tool, summary, options
    case turnCompleted(TurnSummary)                     // final text, tokens, cost, duration
    case turnFailed(String)
    case status(AgentStatus)                            // idle, working, awaitingApproval, finished, error
}
```

Extend these as protocols demand; keep the shape (one enum, harness-agnostic names).

## Ground truth for the CLIs

The installed CLIs are the source of truth. Read them, don't recall them:

- **Codex**: `codex app-server generate-json-schema --out <dir>` writes the full protocol (`ClientRequest.json`, `ServerNotification.json`, `ServerRequest.json`, `v2/*Params.json`). Generate Swift `Codable` types for the subset you use from these files, and regenerate when `codex --version` changes. Transport is JSON-RPC 2.0, one JSON object per line on stdio. Lifecycle: `initialize` → `thread/start` (or `thread/resume`) → `turn/start` per user message; stream `item/*` and `turn/*` notifications; answer `ServerRequest`s (`item/commandExecution/requestApproval`, `item/fileChange/requestApproval`, …) as approvals. `ThreadStartParams` carries `config` (per-thread overrides, used to inject the bridge MCP server) and `developerInstructions`.
- **Claude**: `claude --help`, and a captured transcript. Before writing `ClaudeHarness`, run one real session with the flags above, save stdout to `Fixtures/claude/*.jsonl`, and write the parser against that file. Input is one line per message: `{"type":"user","message":{"role":"user","content":"…"}}`. Resume with `--resume <session_id>` (the id arrives in the `system/init` event). Permissions: `--permission-prompt-tool stdio`; the CLI writes `control_request`/`can_use_tool` lines and reads our `control_response`.

Captured fixtures double as parser tests: every harness parser test replays a real `.jsonl` from `Fixtures/` and asserts the `AgentEvent` sequence.

## Milestones

### M0: Skeleton

`project.yml`, `ParabolicKit` package, empty window with a sidebar and a content area, `swift test` running one test, a `Makefile` (or `justfile`) with `gen`, `build`, `test`, `run`.

**Done when** `make gen build test run` from a clean clone opens the window and tests pass.

### M1: One Claude agent, end to end

`ClaudeHarness` spawns the CLI in a chosen working directory, streams `AgentEvent`s, and `TranscriptView` renders them: markdown text streaming in, tool calls as collapsed cards (name, one-line input summary, expandable output), a working indicator, a stop button (`interrupt`). `Composer` sends text; ⌘↩ sends, ⌥↩ newlines. Sidebar lists workspaces (folders) and their agents; **New Agent** picks harness, model, folder. Agents persist and resume across app relaunch.

**Done when** you can ask a Claude agent to create a file in a scratch folder, watch the text and tool call stream in, quit the app, relaunch, and continue the same conversation with context intact. Parser tests replay a captured fixture.

### M2: Codex agent, same UI

`CodexHarness` over one shared `app-server` process, multiplexing threads by id. Same `TranscriptView`, no Codex-specific view code. Approvals: both harnesses raise `.approvalRequested`; the transcript shows an inline approval card (Allow once / Allow for session / Deny), and `respond` routes the answer back (Codex: JSON-RPC response to the server request; Claude: a `control_response` to the CLI's `can_use_tool` request). A message sent while an agent works steers the running turn.

**Done when** a Claude agent and a Codex agent, each in its own folder, both complete a task that requires an approved shell command, both resume after relaunch, and `grep -r "codex\|claude" Sources/Parabolic/Views` (case-insensitive, excluding display strings and icons) finds no harness branching in views.

### M3: Look and feel

Make it look professionally designed, and close to the Claude desktop app's layout: left sidebar of workspaces and agents, centered transcript column with a readable max width, composer pinned at the bottom with model picker and harness badge.

- **Glass**: sidebar and composer use the system Liquid Glass material (`.glassEffect` / `NSVisualEffectView` fallback); the transcript sits on a quiet solid surface so text contrast never depends on what's behind the window.
- **Motion**: spring animations (`.spring(response: 0.35, dampingFraction: 0.85)` as the house curve) for pane open/close, tool-card expand, and message arrival. Streaming text appends without layout jumps. Honour Reduce Motion.
- **Fonts**: Settings has a transcript font and a code font (`NSFontManager` family picker + size). All agent output renders in them, live-updating open transcripts.
- **Settings window** (⌘,): everything the user sees or picks by default is customizable here, and every change applies live with no relaunch. Sections:
  - **Appearance**: theme (light, dark, system, plus user themes), accent color, and every semantic color the views use (surfaces, text, user bubble, status dots, tool-card and approval tints, diff add/remove). Views read colors only from one theme token set, never literals, so a theme is a plain JSON file of tokens in Application Support that users can copy and edit. Glass intensity and Reduce Motion override.
  - **Fonts**: transcript font, code font, UI size.
  - **Agents**: default harness, default model per harness, default permission mode per harness (including each harness's auto mode, see M6), default folder.
  - **Composer**: send key (⌘↩ or ↩) and the default slash-command set (M6).
  - Later milestones add their own sections to this same window.
- **Performance**: a 2,000-message transcript scrolls at display refresh rate. Use a lazy list keyed by event id; never re-layout earlier messages on a delta.

**Done when** the transcript font change and a theme color change apply live to every open pane, new agents pick up the default model set in Settings, and a 2,000-message synthetic transcript scrolls without dropped frames in Instruments' Animation Hitches template.

### M4: Split view and finish highlighting

`PaneGrid` shows 1–8 panes at once, as many as the window fits (⌘D split right, ⌘⇧D split down, ⌘W close pane, ⌘1–8 focus in reading order). Each pane is a full agent view with its own composer. When an agent's turn completes in an unfocused pane, its border plays a one-shot glow and keeps a tinted accent ring until the pane is focused; awaiting-approval uses a distinct colour. Sidebar rows show the same status dot.

**Done when** four agents run concurrently in a 2×2 grid, and each one that finishes off-focus is visibly marked until clicked.

### M5: Notifications

When `NSApp.isActive == false` and an agent emits `turnCompleted`, `turnFailed`, or `approvalRequested`, post a `UNUserNotification` titled with the agent name, body the first line of its final message (or the approval summary). Clicking it activates the app and focuses that pane. Coalesce: one notification per agent per turn.

**Done when** finishing a turn while another app is frontmost shows a notification, and clicking it lands on the right pane.

### M6: Slash command translation and auto mode

`SlashTable` is a bundled `slash-commands.json` plus user overrides in Application Support. Each entry names a **canonical** command and, per harness, one action:

```json
{ "id": "compact", "aliases": { "claude": "/compact", "codex": "/compact" },
  "actions": { "claude": { "passthrough": "/compact" },
               "codex":  { "rpc": "thread/compact/start" } } }
```

Action kinds: `passthrough` (send the text as a user message), `rpc` (call a harness method via `perform`), `app` (Parabolic handles it: `/clear` → new session in same pane, `/model` → open model picker), `prompt` (expand to a template message), `unsupported` (show an inline notice naming the harness). Settings picks the **default command set** (Claude or Codex): the composer's `/` autocomplete lists that set's names for every agent, and typing one resolves through the canonical id to the target harness's action.

Seed entries: `clear`, `compact`, `model`, `review`, `init`, `status`/`cost`, `resume`, `help`. Fill each harness action from the real CLI (Codex methods from the generated schema; Claude's built-ins from `/help` in a captured session).

`resume` opens the header's **Earlier Conversations** list, between turns only. It holds the conversations this agent has cleared, which stay in its log, and the ones had in its harness's own CLI in the same folder (Claude's session files, Codex's `thread/list`). Opening one resumes it in place, and the conversation it replaces joins the list. A CLI session shows its messages only, and says so.

**Auto mode**: a permission-mode picker in the composer switches each agent between default and its harness's auto mode without restarting it, and Settings picks the default per harness. The agent keeps its mode across relaunch.

- **Claude**, "Auto mode": `--permission-mode auto` at launch, a `set_permission_mode` control request mid-session.
- **Codex**, "Approve for me": `approvalsReviewer: "auto_review"` with `approvalPolicy: "on-request"` on `thread/start`, `thread/resume`, and `turn/start`, which routes approvals to Codex's own risk-reviewing subagent. Both are needed: under `untrusted`, the default mode's policy, Codex ignores the reviewer and still asks the user. The mode goes with each turn, so a switch waits for the running turn to end.

**Done when** with the Claude set selected, `/compact` and `/clear` typed into a Codex agent do the Codex equivalent, the reverse holds with the Codex set selected, and `SlashTable` has unit tests for every seeded entry × harness. On both a Claude and a Codex agent, a harmless command that raises an approval card in default mode runs without one after switching to auto mode mid-session.

### M7: Tool output filtering

`OutputFilter` is a list of rules applied when rendering tool events (never when storing them; raw events stay on disk):

- Collapse file-read results to `path · N lines`.
- Truncate shell output to the last 20 lines, with an expand control showing all.
- Strip ANSI escapes, progress-bar carriage-return spam, and repeated blank lines.
- Hide pure bookkeeping tools (todo updates, plan updates) into a single "updated plan" chip.
- Fold consecutive same-tool calls (e.g., 8 Reads) into one group card.

A per-pane toggle (⇧⌘R, or the side panel) shows raw output. Rules live in one file with one test each, fed from fixture events.

**Done when** a captured session with heavy tool use renders with every rule visibly applied, the raw toggle restores everything, and each rule has a passing test.

### M8: The bridge (inter-agent messaging and app control)

`Bridge` listens on `~/Library/Application Support/Parabolic/bridge.sock`. `parabolic-mcp` is a small CLI target bundled in `Parabolic.app/Contents/MacOS/` that speaks MCP over stdio and relays to the socket. Each agent launches it with `PARABOLIC_AGENT_ID=<id>` in its environment, so the bridge knows the caller. Claude loads it via `--mcp-config <generated json>`; Codex via `ThreadStartParams.config` (`mcp_servers.parabolic`).

Tools (server name `parabolic`):

| Tool | Effect |
|---|---|
| `list_agents` | id, name, harness, model, status, folder of every agent |
| `send_message(to, text)` | delivers `[from <name>]: text` as a user message to the target; queued if the target is mid-turn. If the target asks the user about less than the caller does, the user approves it first, on a card in the caller's transcript |
| `read_transcript(agent, last_n)` | final assistant messages of another agent |
| `open_pane(kind, agent?, url?)` | opens an agent or diff pane in the grid; for `browser`, opens the page in the caller's own browser, which stays hidden until the user shows it |
| `spawn_agent(harness, model, folder, prompt)` | creates and starts a new agent in a new pane |

Inject a short **developer instruction** into every agent (`--append-system-prompt` / `developerInstructions`) naming its own id and these tools.

**Done when** a Claude agent, asked to "ask the Codex agent what files it changed", calls `send_message`, the Codex agent replies with `send_message` back, and both messages appear in both transcripts; and an agent can open a diff pane with `open_pane`.

### M9: Chaining

A chain is an edge `source → target` with a template (default: `Output from {source}:\n\n{final_text}`). On `turnCompleted` from the source, `ChainRouter` sends the rendered template to the target. UI: side panel → "Send Output To" picks a target agent; a chain chip shows in both pane headers; edges persist. There is no limit on chains, or on how long a cycle runs. Each forwarded output and each `send_message` carries how many passes in a row led to it, and a message from the user starts that count again. The chip of a chain in a cycle shows the count live ("12 passes") and has "Stop Loop", which removes the cycle's chains and stops the turns it started. Settings → Agents has an optional limit on passes, off by default, which covers chains and `send_message`. A turn that another agent started and a usage limit stopped doesn't go on by itself after the reset: it says so and waits for Continue, or for a message from the user.

**Done when** a chain Opus agent → Codex agent forwards every finished turn automatically, a cycle A → B → A runs until "Stop Loop" with its passes counted on the chip, halts with a visible notice when Settings has a limit, and the chain survives relaunch; and a chained turn waiting out a usage limit goes on after the reset only when the user chooses Continue.

### M10: Agent browser

Each agent gets its own `WKWebView` instance with a persistent `WKWebsiteDataStore(forIdentifier: agentUUID)`, so cookies and storage are isolated per agent. Hidden by default: ⇧⌘B or the side panel's list shows it in the side panel (address bar, back/forward, reload). Bridge tools:

`browser_navigate(url)`, `browser_read()` (visible text + title + URL), `browser_snapshot()` (interactive elements as `[ref] role "label"` lines), `browser_click(ref)`, `browser_type(ref, text)`, `browser_eval(js)`, `browser_screenshot()` (PNG path the agent can read).

All calls act on the caller's own browser, shown or hidden; using it never opens a pane.

Outside auto mode, the user approves each website that isn't on this Mac, once or until the conversation is cleared or Parabolic quits. That covers every tool above, and pages reached by a redirect, a link or a script. A site is one host name, on any port, with or without `www.`; subdomains are sites of their own. `localhost`, `*.localhost` and loopback addresses are free. The user's own browsing in the pane never asks and allows the agent nothing. This decides which pages open and what the agent is shown; a script on an allowed page can still send requests elsewhere.

Dialogs, downloads (to `~/Downloads`) and file choosers work when the user is the one using the page in a visible pane. For the agent they are refused and it is told. On a page where the agent ran a script they stay off until a reload, since the script may have left something for the user's click to set off; the pane says so.

`browser_read` and `browser_snapshot` include the page's visible frames, each under its address. A frame from a site that isn't allowed is named but not shown, and left blank in screenshots.

**Done when** an agent told to "start a dev server and check the page title in your browser" does it through the bridge with its browser hidden, toggling the browser shows that page in the side panel, and two agents logged into the same site hold separate sessions.

### M11: Git diff viewer

A diff pane per workspace: file list (staged, unstaged, untracked) with +/- counts, and a unified diff with line numbers and syntax-tinted add/remove rows. Data from read-only `git status --porcelain=v2` and `git diff`/`git diff --cached`. Refresh on `fileChange` events and on a filesystem watch of the folder (debounced 300 ms). Clicking a `fileChange` tool card opens the diff in the side panel, scrolled to that file.

**Done when** an agent's edit shows in the diff pane within a second, unprompted, and the diff parser is tested against fixture diffs including renames, binary files, and no-newline-at-EOF.

### M12: OTA updates

Sparkle 2 with `SUFeedURL` = the `releases/latest/download/appcast.xml` URL and an EdDSA public key in `Info.plist`. "Check for Updates…" in the app menu; automatic background checks daily.

`.github/workflows/release.yml` triggers on `release: published`: build Release, sign with Developer ID, notarize and staple, zip, run Sparkle's `generate_appcast` with the EdDSA private key, upload the zip and `appcast.xml` to the release. Secrets the user must add (document them in `RELEASING.md`): `DEVELOPER_ID_CERT_P12`, `DEVELOPER_ID_CERT_PASSWORD`, `APPLE_ID`, `APPLE_TEAM_ID`, `APPLE_APP_PASSWORD`, `SPARKLE_ED_PRIVATE_KEY`. Version comes from the release tag.

**Done when** publishing release `v0.1.1` while `v0.1.0` is installed makes the installed app offer and install the update.

### M13: Claude Code parity

The user wants every agent to do what the Claude Code CLI and desktop app do. Most of it rides the same control protocol M2 uses (`initialize` lists the CLI's commands, models, effort levels and permission mode). Each item at its thinnest working depth, for both harnesses where the harness has it:

- **Mode and model mid-session**: model and effort switch from the composer without restarting the agent, and M6's permission-mode picker gains accept edits and plan (Claude: `set_model`, `set_permission_mode` control requests; Codex: per-turn overrides on `turn/start`).
- **Plan mode**: a plan the agent proposes renders as a card with Approve / Keep planning.
- **Questions**: the agent's multiple-choice questions (Claude's `AskUserQuestion`, Codex's `item/tool/requestUserInput`) render as an inline card the user answers.
- **Subagents**: a subagent's tool calls nest under its parent tool card instead of being dropped (Claude lines with a `parent_tool_use_id`).
- **Attachments and mentions**: paste or drop images and files into the composer; `@` opens a fuzzy file picker for the agent's folder.
- **Context and usage**: the pane header shows context used and the turn's cost; the rate-limit events feed M14's usage meter.
- **Todo list**: the agent's todo or plan updates render as one live checklist pinned above the composer.
- **Session control**: rename, fork, rewind to an earlier message, and `/clear` start a new session in the same pane.
- **Claude verbs**: in Claude panes, show the verbs from Claude's verbs list instead of thinking, reasoning, etc. (Option in settings, default off)

**Done when** each bullet works on a Claude agent in the running app and, where Codex has the feature, on a Codex agent too.

### M14: Usage limits at a glance

A meter at the bottom of the sidebar, always visible: for each CLI, percent used and reset time of each rate-limit window, in the theme's warning color from 80%. Limits belong to the account, so `UsageStore` keeps one value per harness and persists the last one seen with its age.

- **Claude**: the `get_usage` control request (captured in `Fixtures/claude/usage-limits.jsonl`), sent when a turn ends and when a `rate_limit_event` arrives. Decided in M14 by experiment: the event itself doesn't come with every turn, and can be a point off what `/usage` shows.
- **Codex**: `account/rateLimits/read` at launch, then `account/rateLimits/updated` notifications.
- **Mid-turn**: one long turn can spend a whole limit, so while any agent of a harness is mid-turn, one of them is asked again every 30 seconds.

**Done when** every window of both CLIs shows in the sidebar, each percentage and reset time matches Claude's `/usage` and Codex's `/status` (which shows percent left, not used), and a finished turn updates them.

### M15: Auto-caffeinate

While any agent is working (or waiting out a limit reset, M16), hold a `ProcessInfo.beginActivity(.idleSystemSleepDisabled)` assertion, and release it when the last one stops. The display may still sleep unless a second switch (off by default) keeps it on too while an agent works, as `caffeinate -d` does, but not through a wait for a reset. Closing the lid still sleeps the Mac. Settings has an on/off switch (on by default), and the sidebar shows when the assertion is held.

**Done when** `pmset -g assertions` lists Parabolic's assertion while an agent works, and drops it once every agent is idle or the switch is off.

### M16: Limit failover and ping-pong

When an agent's turn stops on a usage limit, the task continues on the other harness, so overnight runs keep going. Settings chooses **Off** (default), **Switch** (move to the other harness once), or **Ping-pong** (move back and forth each time one runs out).

- **Detect**: a limit signal triggers a switch; any other `turnFailed` stays failed. Codex reports `usageLimitExceeded`. Claude's limit-reached shape is uncaptured (every fixture shows `status: "allowed"`) and can't be forced, so build the rest against an injected limit, add Claude detection once a real one is captured, and state in the milestone commit whether it is in.
- **Hand off**: a session can't be resumed across harnesses. `Failover` starts a new session on the other harness in the same pane and folder, using that harness's default model and the closest permission mode that is no looser than the current one. The first message is built from our normalized event log, since the limited CLI can't summarize itself: the original request, recent messages, the todo list, and files changed.
- **Continuity**: the pane keeps one transcript, with a divider naming the switch and why.
- **Both exhausted**: wait for the earliest reset (from `UsageStore`), then resume, except a turn another agent started, which waits for the user's Continue (M9). Switch only to a harness whose window has reset.

**Done when**, with limits and their reset times injected from a debug menu: an agent limited mid-task finishes it on the other harness in the same pane; in Ping-pong a second limit switches it back; and with both limited it waits, then resumes unprompted at the earlier reset.

### M17: Built-in terminal

A lightweight terminal pane in `PaneGrid`, like the Claude desktop app's: the user's login shell in the focused agent's folder, rendered with SwiftTerm. ⌃\` toggles it, ⌘W closes it and kills the shell, and shells die on app quit. It uses the code font and theme tokens. One shell per pane; no tabs or profiles.

**Done when** the terminal opens in the agent's folder, runs a full-screen program such as `vim` or `top` correctly, and `pgrep` finds neither the shell nor its children after closing the pane or quitting the app.

## Out of MVP

Defer until every milestone above is done: MCP server management UI, multi-window, editing chain templates in UI (edit the JSON), cost dashboards, cloud sync.

## Working rules

- **Verify on the real app.** A milestone is done when its criterion is observed in the running app, not when it compiles. Use the `run` and `computer-use` skills to drive it, and attach a screenshot or recording note to the milestone's commit message.
- **Fixtures before parsers.** Any new CLI event shape is captured into `Fixtures/` first, then parsed, then tested against the capture.
- **Unknown events are kept, not dropped.** A harness parser that meets an unrecognized event emits it as a raw, collapsed "unknown event" card and logs it, so protocol drift is visible.
- **One process per Claude agent, one app-server for all Codex agents.** Kill children on app quit (`Process` termination handler plus a process group), and reap orphans on launch.