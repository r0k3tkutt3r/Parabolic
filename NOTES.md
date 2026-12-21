# Notes

## M17: built-in terminal (branch `m17-terminal`, 2026-12-20)

`.terminal(agent)` is a pane like any other, so each agent has at most one, in its own folder. `Terminals` in the app keeps the SwiftTerm views, which is why hiding a pane keeps its shell and scrollback. `Shells` in the kit records each shell's pid and ends it.

Ending a shell means more than signalling its process group, because job control gives every job a group of its own. `ProcessTree` collects everything in the shell's session, plus descendants that left for another session, hangs up on them all, and kills what is left after half a second. Quitting does the same before it returns.

Verified on the real app, driven in the background. The terminal opened in the agent's folder, `vim` edited and saved a file, and `top` filled the pane and was still running after the pane was hidden and shown. A font size change and a switch to light mode applied to the open terminal. Close Pane and quitting each left neither the shell nor its `nohup`'d and disowned jobs. After a forced crash the next launch ended the leftovers. The menu items were pressed rather than the keys: background control can't send ⌃`.

### Decisions

- **⌃` hides, ⌘W closes.** Hiding leaves the shell running, so a dev server survives a toggle. Closing the pane, exiting the shell, deleting the agent or quitting ends it, `nohup` and disowned jobs included.
- **It opens below a lone agent**, not beside it: half a window is too narrow for 80 columns.
- **SwiftTerm is pinned to 1.18.0.** From 1.19 on it has a build plugin that `xcodebuild` refuses until someone trusts it in Xcode.
- **Programs can set the clipboard but not read it** (OSC 52), and only web and mail links open.
- **The 8 ANSI colors are theme tokens.** Themes without them get Parabolic's.

### Open items

- **SwiftTerm 1.18.0 misses the parser security fixes in 1.21**, which hardened its image and escape-sequence parsing. Moving up means trusting its build plugin.
- **The release workflow's Metal step hasn't run on GitHub yet.** 1.18 compiles a Metal shader, so the workflow installs the Metal toolchain first. Watch it on the next release.
- **With four panes open there's no room for a terminal**, so ⌃` does nothing and the menu item is disabled.
- **⌃` itself hasn't been pressed in a test**, only its menu item.
- **After a crash, a job that called `setsid` and lost its parent isn't found.** The next launch ends everything else a shell left.
- **`LoginEnvironment` leaks background jobs that an rc file starts.** It runs the rc files in an interactive shell too, and kills only that shell's group. It predates this milestone; `ProcessTree` would fix it.

## M16: limit failover and ping-pong (branch `m16-limit-failover`, 2026-12-18)

A limit arrives as its own event, `.limitReached`, so any other `turnFailed` stays failed. `Failover.step` then picks one of three things from the policy and from when each harness has room again: stop, run on a harness, or wait until a date. `AgentSession+Failover` carries it out. Staying on the same harness resumes its session. Moving starts a new session from `Handoff.brief`, built from the agent's log, and leaves a `.handedOff` divider in the transcript that opens to show what the new harness was told. The policy is in Settings > Agents, off by default.

`UsageStore` also keeps a block per harness: when a limit that stopped a turn resets. A reading can be 30 seconds behind the limit, so the reading alone would call a spent harness free. The next turn that harness finishes clears its block.

Verified on the real app with Haiku and GPT-6 Luna, in Ping-pong, with limits injected from the Debug menu. A Claude agent limited during a shell command finished its task on Codex in the same pane, and an agent on Codex went back to Claude and finished there. With both limited it said "Waiting for reset", kept the sleep assertion, and went on by itself within seconds of the earlier reset. It did the same when quit and relaunched mid-wait. Switch has only run against fakes.

That run found one bug the fakes couldn't: the brief led with the conversation's first request, so Claude redid a finished task and skipped the interrupted one. The brief now leads with what was asked since the last finished turn, and marks everything before it as background.

**Claude's limit isn't detected yet**: no real one has been captured, so only Codex limits and injected ones trigger failover. Codex's `usageLimitExceeded` is parsed from the generated schema of codex-cli 0.179.0, also without a real capture. Debug > Hit Claude Code's (or Codex's) Usage Limit injects one with a reset time: it stops that harness's running turns and blocks it until then.

### Decisions

- **In Switch, a task that has moved never moves back.** If the second harness runs out too, it waits for that harness's own reset, even when the first has room. The count starts again with the next turn that isn't a continuation.
- **The permission mode can only tighten.** Claude's accept edits becomes Codex's ask first, and stays that on the way back.
- **A message typed during a wait goes along when the task goes on**, also after a relaunch. Stop, `/clear` or turning the setting off ends the wait, and the message isn't sent.
- **A limit nobody can date is retried after 30 minutes.** That covers a limit with no window at 90% or more in the last reading, and a harness whose models don't load.
- **A conversation can't be rewound past a handoff**, because the new harness's session doesn't have that part.
- **The agent keeps its name**, so "Claude 1" can be running on Codex. The badge and the reply headers show the harness.

### Open items

- **Claude detection.** Capture a real limit into `Fixtures/claude/`, then have `ClaudeEventParser` emit `.limitReached` for it. Nothing else needs to change.

## M15: auto-caffeinate (branch `m15-auto-caffeinate`, 2026-12-18)

`KeepAwake` holds one `ProcessInfo` idle-sleep activity for as long as a closure says so, and asks again whenever something observable that closure read changes. The app's closure is the Settings switch and `AgentStore.hasWorkingAgent`. The sidebar's brand bar says "Awake" while it's held, and the switch is in Settings > Agents, on by default.

Verified on the real app with `pmset -g assertions` sampled every 0.3 seconds. With a Claude and a Codex agent overlapping, one `PreventUserIdleSystemSleep` named "Agents are working" was held from the first send, through Claude finishing, until Codex finished. Switching the setting off mid-turn released it and switching it on took it again. Left off, the setting survived a relaunch and a working agent held nothing. Quitting mid-turn released it. The tests read the same assertions through IOKit. No test let the Mac actually reach idle sleep.

### Decisions

- **An agent waiting for an approval or an answer doesn't count as working.** Otherwise one unanswered card would keep the Mac awake all night. Answering it takes the assertion again.

## M14: usage limits at a glance (branch `m14-usage-limits`, 2026-12-18)

`UsageStore` keeps one reading per harness, the limit windows and when they were read, in `usage.json`. Claude agents report theirs as `.rateLimits` events. Codex's arrive on the shared app-server's own stream, because they belong to no thread: `CodexRateLimits` takes the full read made at every server start and merges the sparse updates into it. `UsageMeter` draws both at the bottom of the sidebar.

Verified on the real app. The meter's four windows matched `/usage` (16% and 48% used, resets 8:40 PM and Mon 12 AM) and Codex's `/status` (100% and 89% left, resets 8:46 PM and 3:36 PM on Dec 24). Codex's showed at launch with no agent running. During a 75-second command the readings refreshed every 30 seconds on both harnesses, and a finished turn refreshed each within the same second. After a relaunch Claude's last reading came back with its age. A reading edited to 86% drew in the warning color, and one whose reset had passed read "has reset".

### What the CLIs do

- **Claude's `rate_limit_event` is a poor source.** Of four short turns in one session, only the first sent one. It gave 0.47 for 47.1%, which `/usage` rounds up to 48%. `get_usage` with `skip_behaviors` agrees with `/usage`, costs no tokens, and answered within 0.3 seconds mid-turn.
- **A newly started `claude` can show `/usage` up to a minute old.** It reuses the last answer any process fetched, while a process that has just worked fetches a new one. The meter can therefore be briefly ahead of `/usage` in a terminal; compare them a minute after the last turn.
- **Codex's 5-hour window slides while unused**: at 0% its reset is always five hours from the read.

### Open items

- **Claude limits that cover one model are only partly handled.** `seven_day_opus` and `seven_day_sonnet` would show by name. `get_usage` also has a `model_scoped` list, empty on this account, so its shape is uncaptured and ignored.
- **Claude has no reading until its first turn on a new install**, since nothing asks for one at launch.
- **An agent that was resumed against a Codex thread that no longer exists stays stopped** until `/clear`. Seen on Codex 1; it predates this milestone.

## M12: OTA updates (branch `m12-ota-updates`, 2026-12-17)

Sparkle 2.11 checks `releases/latest/download/appcast.xml` daily and from Parabolic > Check for Updates. `scripts/release.sh` is the one place a release is built: it archives with the tag's version as both version numbers, signs with Developer ID and notarizes when it has the secrets, zips, and runs Sparkle's `generate_appcast`. `.github/workflows/release.yml` runs it on `release: published`, uploads the zip and appcast, and only then marks the release latest. `RELEASING.md` lists the secrets and how to cut and test a release.

Verified on the real app. Release `v0.1.1` was published on GitHub and the workflow built and uploaded it in 3 minutes. An installed 0.1.0 reading the real feed offered 0.1.1, downloaded it from the release, accepted its EdDSA signature, replaced itself and relaunched as 0.1.1; the installed binary is byte-identical to the workflow's build. Afterwards Check for Updates said it was up to date. Before that, the same flow passed against a localhost feed.

### Decisions

- **The build number is the version** (`0.1.1`), since Sparkle compares `CFBundleVersion` and it was stuck at 1.
- **Without the Developer ID secrets a release still ships, ad-hoc signed and unnotarized.** Sparkle accepts such an update because the EdDSA signature is what it checks; Gatekeeper blocks a fresh download of it on other Macs. `v0.1.1` shipped this way.
- **A release becomes latest only after its appcast is uploaded**, so a failed build never leaves installed copies reading a 404. Create releases with `--latest=false`.
- **Debug builds never check in the background**, so a `make run` build doesn't replace itself with a release. Check for Updates still works in them.
- **The feed URL is a build setting** (`SPARKLE_FEED_URL`), so a test build can point at localhost.
- **The Sparkle private key is in the login keychain** under the account `dev.parabolic.Parabolic`, and in the `SPARKLE_ED_PRIVATE_KEY` repository secret.

### Open items

- **The feed works only while the repository is public.** A private repository's release assets need a GitHub login.
- **No Developer ID certificate yet**, so the signed and notarized path of `release.sh` has never run.

## M11: git diff viewer (branch `m11-diff-viewer`, 2026-12-17)

`WorkingTreeDiff` joins `git status --porcelain=v2 -z` with `git diff --cached` and `git diff`: status decides which files show and how they changed, the parsed patch (`UnifiedDiff.swift`) supplies numbered lines. Untracked files are read from disk as added lines. `Fixtures/git/capture-git.sh` rebuilds the fixtures from a scratch repository: a rename, a binary file, no newline at end of file, new, deleted and mode-only files, a path with spaces, and a merge conflict.

Verified on the real app with a Haiku agent in a scratch repository. Its edit of `README.md` was in the pane 0.9 seconds after the file changed, with no click, as were a file written from a shell and a `git add`. Clicking the agent's Edit and Write cards opened the diff beside it and scrolled to that file, past a 150-line file. The list sat beside the diff in a wide pane and above it in a narrow one. File > Show/Hide Changes (⇧⌘G) and the header's Changes toggle opened and closed the pane. Not run: a live Codex edit; its cards name their files the same way, which a test checks against the Codex capture.

### Decisions

- **Claude's edits are `fileChange` events too.** A successful `Write`, `Edit`, `MultiEdit` or `NotebookEdit` now also emits one, as Codex's file changes do, so the pane reloads on either harness's edits.
- **Clicking a finished edit card opens the diff** instead of its output, which only says the file was written. Raw output keeps the old card.
- **The folder watch is FSEvents with a 300 ms latency**, on the folder and on the repository's git folder when it lies outside it. Loads run one at a time and are never cancelled midway; changes during a load queue one more.
- **A file staged and changed again is listed twice**, once per area, as `git status` shows it.
- **Untracked files over 1 MB show only their name.**

### Open items

- **A folder whose build writes constantly reloads about three times a second**, because ignored files still wake the watch.
- **Diff rows wrap** rather than scroll sideways.

## M10: agent browser (branch `m10-agent-browser`, 2026-12-16)

`AgentBrowser` (a package target of its own, since `ParabolicKit` imports no UI) holds one `WKWebView` per agent and does what the `browser_` tools ask. `BridgeTool.swift` defines the tools, and `PageScript.swift` is the JavaScript they run, in a content world the page can't reach. The tests drive real web views against a small local server.

Verified on the real app. A Haiku agent and a Codex agent, told to "start a dev server and check the page title in your browser", did it through the bridge with their browsers hidden, and looked at a screenshot. Two agents signed in to one site stayed different users, also after a relaunch. A hidden page ran at 61 frames a second. Showing the browser kept the page's state, and the address bar, back, forward, reload, the failed-page view, and hiding and showing from the globe button and the File menu all worked. A page stuck in a script was replaced on screen and its process ended. With the main window closed the browser kept working, and reopening the app brought the window back. Not pressed: ⇧⌘B itself; its menu item was used.

### Decisions

- **A hidden browser lives in an invisible window.** WebKit stops animations and slows timers to about one a second in a page that isn't in a visible window. A transparent window counts as visible, so pages run at full speed. A pane borrows the web view and gives it back.
- **The browser tools never ask for approval**, even in "Ask first" (the user's call, for now). See the open item.
- **One page per agent.** A link that wants a new window opens in the same one.
- **`browser_type` replaces a field's text**, and a trailing newline presses Return.
- **Screenshots go to a temporary folder**, and Claude gets a `Read` rule for its own, or "Ask first" would ask about each one.
- **A script gets 20 seconds.** If it blocks the page for good, the next page opens in a new web view.
- **Only web pages open.** Links to other apps and downloads are refused, and the agent is told.

### Open items

- **Your own instructions can send agents to another browser.** With a global rule to use Rocket, both CLIs used Rocket for "your browser" although Parabolic's instructions say which one is meant. A project's `CLAUDE.md` or `AGENTS.md` that names the `browser_` tools settles it.
- **A misled agent can use its browser against you.** In "Ask first" it can still send project data to any site, or act on a site you signed in to there, and no card appears. The middle ground is to ask only for sites that aren't on this Mac.
- **Alerts are dismissed and questions answered "no"**, also when the user is the one clicking. The agent is told what the dialog said.
- **No downloads, file uploads or text inside frames.** A snapshot lists a frame's address, which the agent can open.
- **Behind the lock screen pages slow down**, because nothing is visible there.

## M9: chaining (branch `m9-chaining`, 2026-12-16)

`ChainRouter` holds the chains and decides where a finished turn goes. `AgentStore` delivers the result through the same inbox `send_message` uses, so a busy target gets it when its turn ends and a quit doesn't lose it. Chains are saved in `workspaces.json`, each with its template. The arrow in an agent's header, or File > Send Output To, picks the targets; chips on both agents show the chain.

Verified on the real app with a Haiku agent chained to a Codex agent (Haiku stood in for the spec's Opus). Two finished turns went to Codex, the second after a relaunch. With a chain back, one message made five hops, and the sixth turn stopped with a notice. Unchecking the target in the File menu removed the chain and its chips. Not clicked: the pop-up menus in the pane header, which need full-screen control to open. The arrow's menu shows the same list as the File menu; the chip's "Show Agent" and "Stop Sending Output" are untested.

### Decisions

- **The limit counts hops, not circles**, as the spec says, so a straight line of seven agents also stops at the sixth.
- **Any message from the user starts the count again**, even one that steers a running turn.
- **`send_message` and `spawn_agent` pass on the sender's count**, so a circle made of a chain one way and a message the other still halts. Two agents that only message each other still have no limit.
- **Stopped, failed and wordless turns aren't sent on.**

### Open items

- **Edit a template with Parabolic closed.** It rewrites `workspaces.json` whenever anything changes. A file that doesn't parse loads as empty, and is kept as `workspaces.unreadable.json`.

## M8: the bridge (branch `m8-bridge`, 2026-12-16)

`BridgeServer` listens on `bridge.sock` and speaks MCP. `parabolic-mcp` only names its agent on the first line and then copies bytes, so every tool is defined in `BridgeTool.swift` and done in `AgentStore+Bridge.swift`. The bridge tests run the real `parabolic-mcp` binary over a real socket.

Verified on the real app with Haiku and Codex agents. Claude, asked to "ask the Codex agent what files it changed", sent the question while Codex was mid-turn. It arrived when that turn ended, Codex answered with `send_message`, and both messages showed in both transcripts. Claude opened a diff pane on Codex's folder. A resumed Codex thread spawned a Haiku agent through an approval card, and the new agent did its task and messaged Codex back. Claude opened a page in its browser without changing the layout, and the globe button showed it. M7 was checked again by loading both `heavy-tools` captures into the app: every rule applied, and raw output restored everything through the split header's button and the menu command behind ⇧⌘R.

### Decisions

- **`spawn_agent` asks for approval in "Ask first"; the other tools never do.** It starts a new process on the user's usage. The new agent gets its creator's permission mode.
- **An agent's browser is hidden until the user shows it** (the user's call), so `open_pane` with kind `browser` loads a page without opening a pane. The page loads at once and stays alive while hidden.
- **Messages waiting for a busy agent are saved with it**, and start a turn on the next launch if Parabolic quits first.
- **The diff and browser panes are minimal.** M11 and M10 build them out. The diff reloads when an agent in that folder starts or stops working, not on every file change.

### What the CLIs do

- **Codex merges a dotted `mcp_servers.parabolic` key** in a thread's `config` with the user's own servers.
- **Codex asks about MCP tools with `mcpServer/elicitation/request`**, not an approval request, and forgets "for session" answers, so `CodexHarness` remembers them.
- **In Codex's auto mode its reviewer judges `spawn_agent`** and no question reaches Parabolic.
- **Claude records its system prompt once per conversation.** A conversation started before M8 gets the tools, but not the instructions until it is compacted or cleared.

### Open items

- **A message can reach an agent in a looser mode.** An "Ask first" agent can ask one in auto mode to do something. The instructions say such a message carries no permission, but nothing enforces it.
- **Two agents can keep messaging each other.** The instructions discourage it; there is no hop limit like M9's.
- **Only one copy of Parabolic has a bridge.** A second one, such as a debug build beside the installed app, runs its agents without it.
- **`developerInstructions` may replace `developer_instructions`** from the user's own Codex config. Not tested; this machine has none.

## M7: tool output filtering (branch `m7-output-filter`, 2026-12-15)

The rules live in `OutputFilter.swift` and run when a transcript is drawn; the session log stays raw. The `{}` button in the toolbar, or in a split pane's header, switches one pane to raw output, as does ⇧⌘R. The choice is saved with the pane.

Verified on the real app with a Haiku agent: five reads folded into one group, four task calls became one "Updated plan" line, and a noisy command showed its last 20 lines, then all of them. Raw output brought back every row and escape code, and survived a relaunch. The screen then locked, so the Codex check was a live Codex turn drawn off screen by the app's own pane views, filtered beside raw. Not clicked: the toggle in a split pane's header, and ⇧⌘R.

### What the CLIs do

- **Claude offers its to-do tools only on some models.** Haiku has them only with `CLAUDE_CODE_ENABLE_TODO_TOOLS=1` in the environment, which Parabolic doesn't set. M13's live checklist needs a decision on that. They are now `TaskCreate` and `TaskUpdate`, not `TodoWrite`.
- **Codex tracks goals, not plans.** No model offered here has `update_plan`, so `turn/plan/updated` was never captured and still shows as an unrecognized event. `thread/goal/updated` repeats with every token count; the parser keeps only changes of goal or status.
- **An active Codex goal starts new turns by itself** when a turn ends without finishing it.

### Open items

- **Claude's approval card can hide the command.** When Claude describes a short command, the card shows only the description ("Run noisy.sh script"), because `detail` replaces `summary` in `ApprovalCardView`. It predates M7.
- **An approval card between two calls ends a group**, so agents in "Ask first" fold less.
- **The initialize answer names the account's email.** `capture-approvals.py` now leaves that line out and scrubs addresses.

## M6: slash commands and auto mode (branch `m6-slash-commands`, 2026-12-15)

Verified on the real app with a Haiku agent and a Codex agent. With the Claude set picked, `/compact` and `/clear` on Codex compacted and started a new session; with the Codex set picked, `/compact` and `/new` did the same on Claude. After each clear, the agent couldn't recall the earlier conversation. On both, `touch` raised an approval card in the default mode and ran without one after a switch to auto: between turns on Codex, during the turn on Claude. The modes survived a relaunch.

### What the CLIs do

- **Codex ignores `auto_review` under `approvalPolicy: "untrusted"`.** Auto mode sends `on-request` with it.
- **Codex's `/compact` mid-turn aborts the running turn**, so commands that start a turn are refused until it ends.
- **A Codex review can't be steered.** Nor can a compaction. `AgentSession` holds messages sent during either and sends them when it ends. `review/start` also answers with a different turn id from the one `turn/started` reports, and only the second can be interrupted.
- **Codex reviews never ask for approval, even in "Ask first".** A captured review ran `touch` in the project unasked. `review/start` has no field for it, so the transcript says so when a review starts in that mode.
- **Claude refuses auto mode on some models** (Haiku 4.5). The agent drops back to "Ask first" and the transcript says why.
- **Claude's `/status` and `/help` don't exist under `-p`**, so Parabolic answers both itself.

### Open items

- **A denied Codex review has only been tested by editing a captured approval.** No real denial was provoked.
- **The blank transcript from M4 happened once more**, on the first message after a `/clear`, and not again on the same steps. `TranscriptView.follow` now scrolls to the last row by id whenever the agent isn't working, which closes one likely path. The cause is inferred from the code, not proven.
- **`/cost` on Codex shows this agent's tokens**, not account limits. Those come with M14.
- **Codex's `warning` notifications are ignored.** They concern the user's Codex setup and repeat on every thread.
- **Edits to the user's `slash-commands.json` apply when Parabolic next comes to the front**, not while it sits beside the editor.
- **Cleared conversations stay in the agent's log but can't be reopened.** M13's session control is the place for that.

## M5: notifications (branch `m5-notifications`, 2026-12-13)

Verified on the real app with Parabolic in the background. Finished and approval notifications appeared, titled with the agent name and showing its folder and status. Clicking one brought Parabolic forward and focused the right pane, in three cases: the agent already in a pane, the window closed (it reopens), and the window open (no second window appears).

### Open items

- **A deleted agent's notification stays in Notification Center.** `removeAgent` doesn't clear it. Clicking it only activates the app, because `Notifier.open` skips unknown agents. The fix is a store hook on removal that the Notifier uses to call `removeDeliveredNotifications`.
- **The focus watcher fires on any layout change.** `Notifier.watchFocus` tracks all of `store.layout`, so splits and closes also re-arm it and clear the focused agent's notification. It's cheap and correct. Tracking only `focusedAgent` would need it to be a stored observable property.
- **"Stopped" covers an interrupt with no detail.** An aborted stream while the app is in the background reads just "Stopped", with no reason. The parser doesn't say why the stream aborted.
- **One end-of-turn alert per sent message.** `AgentSession.awaitingTurnEnd` is set by `send` and cleared by the first finished or stopped alert. A turn that ends without the user sending anything gets no alert. That's right today, because every turn starts from `send`. M8's `send_message` and M9's chains must go through `send`, or their turns will end silently.
- **Approvals always alert, and each one replaces the last.** Three approvals in one turn show three banners in a row, each with sound, under one Notification Center entry.
- **Window identity is matched by prefix.** `Notifier.isMain` treats a window whose identifier starts with `main` as the main window, following SwiftUI's `main-AppWindow-N` naming. If SwiftUI changes that scheme, a click with the window open would open a second window.
- **The click itself wasn't automated.** Computer use can't see or click notification banners, because macOS blocks the notification UI from it. The user clicked each one by hand. There's no automated test of the click path.

## M4: split panes and finish highlighting

Open items left after M4 (split panes and finish highlighting, branch `m4-split-panes`, 2026-12-13).

### Bugs to watch

- **Transcript can open blank in a short pane.** The lazy transcript's bottom anchor uses estimated row heights. Once rows are measured, the scroll offset can sit past the content. Single-pane mode has the same root cause: it opens slightly past the last row. A short split pane shows nothing until it is scrolled or focused. The current fix is in `TranscriptView`'s `onScrollGeometryChange`: when idle and at the bottom, it scrolls to the last row by id. That held across four launches, several window resizes and two off-focus turns. One earlier build with the same transcript code still showed a blank pane once. To debug, log `ScrollGeometry` (offset, visible rect, content and container size) to stderr, run the binary directly with `2> file`, and reproduce. Approaches that did not work: `defaultScrollAnchor(.bottom, for: .sizeChanges)`, scrolling to the bottom edge on geometry change, scrolling by id in `onAppear`, and clamping when the visible rect is past the content.
- **`make run` sometimes starts with no window.** It happens when the app is relaunched right after `pkill`. Running `open` on the app again brings a window up. There's also no "New Window" menu item, because `CommandGroup(replacing: .newItem)` removed it. Not investigated.

### Small gaps

- **"Finished" also labels failed turns.** `Attention.finished` covers `turnFailed` too, including turns cut off by quitting the app, which get marked unseen at launch. Consider a separate failed state with the error colour.
- **The unseen mark doesn't persist.** `AgentSession.hasUnseenResult` lives in memory only, so it is lost on relaunch.
- **⌘N no longer clears a typed new chat.** If the focused pane already shows an empty New Chat with the same folder, ⌘N changes nothing, so typed text stays.
- **Pane numbers follow the tree order.** A 2×2 built by splitting right, then down, then down from pane 1 numbers top-left 1, bottom-left 2, top-right 3, bottom-right 4. That isn't reading order.
- **Split sizes are fixed.** Panes always share space equally, with no draggable dividers.
- **The window menu shows tab commands.** "Show Previous Tab" and "Merge All Windows" appear. Turning off window tabbing would remove them.
- **The composer's focus heuristics are in AppKit.** In `SendingTextView.takeFocus`, the composer doesn't take the keyboard while a child window (a popover) is open, or when a click put the keyboard in another text view. A new kind of popup may need the same care.

### Spec items not yet observed

- **Unfocused-pane approval card, approved by clicking.** The amber ring was verified. Clicking Allow on the card in an unfocused pane was not exercised.
- **⌘W on the last pane.** The window-close fallback is untested.

### Testing

- **Use Haiku for test agents.** Claude 1, 2 and 3 in the local app state are on Haiku. Their transcripts contain test prompts.
- **Pre-test state backup.** `workspaces.json` from before M4 testing is at `/private/tmp/claude-501/s/923775003892/scratchpad/workspaces.backup.json`. That's a scratch folder, so it may be cleared.
