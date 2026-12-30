# Notes

## Steady scrolling and a live status line (branch `fix-status-scroll`, 2026-12-28)

The transcript no longer uses `LazyVStack`. `TranscriptRows` draws the rows near the screen and `RowStack` leaves exactly their height for the rest. `RowMeasurer` learns heights out of sight, a few rows at a time.

- **Never correct the scroll after a height changes.** SwiftUI's `scrollTo` lags and clamps when the content grows in the same step. `RowColumn` holds the first row on screen in place and moves what's above it instead. The gap that leaves at the top is closed once nothing scrolls.
- **Following the end is judged by where the scroll moved** (`EndFollowing`), not by scroll phase or `isPositionedByUser`. A programmatic scroll just as the reader begins ends the phase under their fingers.
- **Pass a transcript's lines by reference** (`TranscriptLines`). As an array, SwiftUI compares every row on each word of a reply.
- **The status line moves while the message box glows.** The glow's sweep lasts 5 seconds, but it used to pause the status line for the whole turn.
- Testing scrolls needs the display on: with the screen locked, wheel events and animated scrolls do nothing.

## Smart compact (branch `smart-compact`, 2026-12-27)

Once a conversation passes 300k tokens, or 70% of the model's window, Parabolic asks the agent to mark its next stopping point with `ready_to_compact`. When that turn ends, Parabolic compacts the conversation and sends the agent on with the next step it wrote down.

`SmartCompact` decides and holds every text. `AgentSession+Compaction` carries it out. `AgentRecord.compaction` survives quitting, and `CompactionRun` is the compaction under way. `TurnSummary.role` tells a pause and a compaction from a turn that finished work, so chains, alerts, the brief and the transcript can each skip them.

### Decisions

- **The reminder says to end the turn "even if more tasks are left", and that the rest comes right after.** Without those words, no agent marked between two tasks in 8 runs: they went on to the end. With them, Haiku did in 7 of 8 and Luna in 2 of 8. The others finished everything in one turn, and some marked at the end. It never says to stop at once.
- **What the user types during a compaction is saved with it**, so quitting doesn't lose it. A typed `/compact` still loses such a message, as before.
- **Only a plan from the turn that ends holds a compaction back.** The spec says any waiting plan. A plan the user had passed over then blocked every later one, and the agent stopped with work left.
- **The compaction's own end is told apart by the harness**, as `AgentEvent.compactionEnded`. Claude can run a turn of its own between the request and the compaction.
- **A compaction whose turn has no checkpoint borrows the one before.** Without it, rewinding to the next message would start the conversation over.

### What the CLIs do

- **Claude never calls a refused `/compact` an error**, not even at a usage limit. The `result` line has `local_command: "compact"`, and the reason is in `compact_error` or, with nothing to compact, only in the result's text.
- **Claude repeats an old "Compaction canceled." line** after a later compaction that works. Its `uuid` is the same.
- **Codex takes no instructions for a compaction**, so the notes join the history with `thread/inject_items` before the turn's end is reported.
- **Claude still runs a `/compact` that was waiting when Stop was pressed.** It ends as usual, so nothing hangs.
- **A Codex subagent works on through its agent's compaction**, and its result still arrives.

### Checking it

Quit the app and set a lower limit with `defaults write dev.parabolic.Parabolic compactAfter -data "$(printf 90000 | xxd -p)"`. Claude can start at 56k with many tools, so a limit under that compacts over and over. `PARABOLIC_LIVE=1 swift test --filter SmartCompactLiveTests` covers Stop and a message during a real compaction.

## Token count at launch (2026-12-26)

The Token burn card showed "…" for six seconds or more after launch, because every launch read every Claude and Codex log again (1.78 GB in 874 files here). `TokenUsage` now keeps what each log held in `tokens.json` and reads that file before the first frame, then rescans only the logs that changed.

- **Raise `Snapshot.currentVersion` when the counting changes.** Logs that never change again are never read again, so they would keep their old counts.
- **The file is saved at most every five minutes.** Working agents change their logs constantly. The next launch catches up on whatever was missed.
- **The scan searches for the usage marker, not for line breaks.** Splitting the logs into lines was about 78% of the old scan.

## Agent tree (branch `agent-tree`, 2026-12-26)

The sidebar's Agent Tree button (⇧⌘T) covers the panes with a live tree of who started whom: orchestrator, workers, subagents, to any depth. A dot's fill is its model's family and its ring is its status. A pulse runs along the line for each message and result. Clicking a dot opens its agent, at the subagent's card where the transcript has one.

`AgentRecord.parent` holds the link between agents. `AgentStore.deliver` is the one way a message gets from agent to agent, so linking and pulsing happen there. `AgentEvent.subagent` reports each subagent a harness runs, and `Transcript` keeps every state with its place, which is how a rewind brings them back. `AgentTree` builds the dots, `AgentTreeLayout` places them, `AgentTreeDrawing` has the curves and routes, and the views only draw.

### Decisions

- **The first agent to start or message another is its parent, for good.** A later sender only pulses. Clearing or removing an agent ends its links.
- **Finished is green whether or not it has been seen.** The tree shows state, and the sidebar shows what is new.
- **A finished agent leaves the tree** (the user's call, 2026-12-26, from six concepts). Its ring turns green, its dot runs home along its line as a drop, and its place closes. `AgentTreeExits` has the rules and the timing, and works on what is on screen, so one that finished before the tree opened never shows. Failed, stopped and waiting ones stay, a finished parent waits for all under it, and new work brings an agent back. A lead goes after its last agent, even while it works. Under Reduce Motion they fade.
- **The tree isn't laid out in a `GeometryReader`.** SwiftUI ran the steps of an exit on time but drew them only once something else changed.
- **Failed and stopped subagents of earlier tasks fold into "+N".** The fold keeps no agent and no tree on screen. A task starts when a message starts a turn, so `/status` folds nothing.
- **A subagent's request outlives its agent's turn.** `Approval.subagent` and `Question.subagent` say who asks. The agent needs input for as long as one is open, and it alerts once.
- **Stop stays while a subagent works on after its agent's turn.** On Codex it ends the agent's own turn first, and the subagents when pressed again.
- **Messages for a Codex thread nobody owns yet are held for two seconds**, up to 256 lines or 1 MB, because a subagent can start before the call that names it returns.

### Accepted as they are

- A chain thousands of levels deep overflows the stack.
- After a relaunch, the dot of a Claude subagent whose start isn't in the transcript opens its agent, but no card.
- Claude's task notifications are taken in the order they arrive. A late one could end a newer run early; no capture shows that.
- After a handoff, a Codex subagent known only by a short model name changes color.
- A long name's label covers a line that passes behind it.
- Claude Code reports an empty turn when a background subagent checks in, which shows as "Done in 0.0s".

### Checked in the app

Driven in the background with Haiku and Luna agents: a tree four layers deep, every ring, pulses both ways and the dashed one between two workers, waiting subagents of both harnesses, Stop on a background subagent, rewinding, forking, a denied spawn, removing an agent mid-turn, eight panes, a narrow window, the light theme and a relaunch.

Not checked there: a Codex subagent's own subagent (tests replay a real capture), hovering, Reduce Motion, VoiceOver's order, and whether macOS shows one banner per request.

## Sidebar cleanup (branch `sidebar-cleanup`, 2026-12-29)

Workers that orchestrators spawn in other folders used to pile up in the sidebar. A folder added only for workers (`Workspace.isForWorkers`) isn't listed, and its chats go under the orchestrator's folder (`SidebarGroups`). A finished worker's pane closes and its chat leaves the sidebar (`FinishedWorkers`), unless the setting is off. Folders can be sorted.

### Decisions

- **Only folders that `spawn_agent` added go away.** One the user has started a chat in stays, even if workers run there too. Folders already in the sidebar stay, because saved data doesn't say which ones a worker created.
- **A worker is an agent that `spawn_agent` created.** One that only got a message isn't, though it has a `parent`. The starter must still exist at creation, or the agent would become the worker of whoever messaged it next.
- **Hidden isn't deleted, and isn't saved.** The orchestrator can still read and message the worker, and it's worked out from the agent's state, so more work brings it back. Nothing but Parabolic's own chat logs is ever deleted, and only when an agent is removed.
- **Failed, stopped and waiting workers stay.** So does one whose last turn ended on a plan the user hasn't answered: Codex proposes plans that way, and its state then reads "Finished".
- **"No pane shows the agent" counts its terminal and browser panes too.**
- **Removing an orchestrator deletes hidden workers under it at any depth**, but stops at a worker that is still listed. That one keeps its own hidden workers.
- **The setting doesn't affect folders.**
- **The filter field also shows while a chat is hidden**, since only it finds one, and stays while it's in use or a filter is on. So "Needs input" brings it up too.
- **The folder deletion alert counts only finished workers listed under other folders.** Those in a folder added for them go with "all chats in this workspace".
- **A sort order this version doesn't know loads as Oldest First.** As an error, it would make all of `workspaces.json` unreadable.

### Known limits

- A pane is checked only after a turn ends or a compaction succeeds. If the last reason to stay goes away otherwise (the final compaction fails, a chain is removed, a draft is cleared, focus moves away, the setting is turned on), or a finished worker's pane is restored at launch, the pane stays until the user closes it.
- With scroll bars always shown and a list long enough to scroll, the + buttons move 17 pt left of the sort button. Otherwise they line up.
- Deleting a worker folder from the sidebar can leave its saved record behind while a worker in it is listed under another folder.

### Not yet checked in the app

- The removal warning's count of workers, and the folder deletion alert.
- The filter field coming with the first hidden chat, and staying while it's typed in.
- The sort button's place. In a copy of the layout measured offscreen, it lined up with the + buttons at two sidebar widths.
- The look of the Settings row, and the folder list in Connections.
- The sort button's hover and press look, tooltips on hover, VoiceOver, and the sort and row-removal animations.

## Closing the open items (2026-12-21)

Three parallel lanes went through every open item in this file. What is still open stays under its milestone below.

- **Panes**: up to eight, limited by what fits the window. Dividers drag, their sizes are saved, and a double-click evens them. Numbers follow reading order.
- **Conversations**: the clock button and `/resume` reopen cleared ones, and sessions the CLI has for the same folder.
- **Browser**: page dialogs, downloads and file choosers work for the person clicking, never for the agent. `browser_read` and snapshots include frames.
- **One copy at a time**: a second copy shows the first and quits.
- **The display can stay on** while agents work, with a second switch under the keep-awake one, off by default. It lets go during a wait for a reset.

Verified on the real app with Haiku agents: both kinds of approval card, a loop of more than 15 passes and Stop Loop, clearing and reopening a conversation, eight panes, dragging and relaunching, the terminal with four panes open, ⌃` and ⇧⌘B as real keys, `/resume`, closing the last pane, page dialogs and a download. The first download waits for macOS to ask about the Downloads folder, and the app stands still until that is answered. That run found three bugs the tests couldn't, all fixed. Theme colors crashed the app when SwiftUI resolved them off the main thread. Wrapping text in a notice or the side panel set the window's least height and pushed its content past the edges, so `RootView` now gives neither a say in it. Close Pane once closed the window; that was seen once, and its cause is inferred.

### Decisions

- **Accepted as they are**: pages slow down behind the lock screen, each approval shows its own banner, ⌘N keeps typed text, diff rows wrap, and Codex's setup warnings stay hidden.
- **The repository stays public**, because the update feed needs it.
- **An outside edit to `workspaces.json` is kept aside, not merged.** It goes to `workspaces.outside.json`, with a notice. Quit first to edit the file.

### Not yet checked in the app

- A notification click.
- Continue after a usage reset, and `/cost` on Codex.
- The diff pane during a build that only writes ignored files, and dividers with VoiceOver.
- The blank transcript didn't come back in about ten launches. Its cause was reproduced outside the app.

## M17: built-in terminal (branch `m17-terminal`, 2026-12-20)

`.terminal(agent)` is a pane like any other, so each agent has at most one, in its own folder. `Terminals` in the app keeps the SwiftTerm views, which is why hiding a pane keeps its shell and scrollback. `Shells` in the kit records each shell's pid and ends it.

Ending a shell means more than signalling its process group, because job control gives every job a group of its own. `ProcessTree` collects everything in the shell's session, plus descendants that left for another session, hangs up on them all, and kills what is left after half a second. Quitting does the same before it returns.

Verified on the real app, driven in the background. The terminal opened in the agent's folder, `vim` edited and saved a file, and `top` filled the pane and was still running after the pane was hidden and shown. A font size change and a switch to light mode applied to the open terminal. Close Pane and quitting each left neither the shell nor its `nohup`'d and disowned jobs. After a forced crash the next launch ended the leftovers. The menu items were pressed rather than the keys: background control can't send ⌃`.

### Decisions

- **⌃` hides, ⌘W closes.** Hiding leaves the shell running, so a dev server survives a toggle. Closing the pane, exiting the shell, deleting the agent or quitting ends it, `nohup` and disowned jobs included.
- **It opens below a lone agent**, not beside it: half a window is too narrow for 80 columns.
- **SwiftTerm is pinned to 1.21.0**, and every `xcodebuild` passes `-skipPackagePluginValidation` for its build plugin. The plugin only runs git locally. Read it again before moving the pin.
- **Programs can set the clipboard but not read it** (OSC 52), and only web and mail links open.
- **The 8 ANSI colors are theme tokens.** Themes without them get Parabolic's.

### Open items

- **After a crash, a job that called `setsid` and lost its parent isn't found.** The next launch ends everything else a shell left. Tagging the environment doesn't help: macOS hides it for its own binaries, such as `sleep` and `zsh`.

## M16: limit failover and ping-pong (branch `m16-limit-failover`, 2026-12-18)

A limit arrives as its own event, `.limitReached`, so any other `turnFailed` stays failed. `Failover.step` then picks one of three things from the policy and from when each harness has room again: stop, run on a harness, or wait until a date. `AgentSession+Failover` carries it out. Staying on the same harness resumes its session. Moving starts a new session from `Handoff.brief`, built from the agent's log, and leaves a `.handedOff` divider in the transcript that opens to show what the new harness was told. The policy is in Settings > Agents, off by default.

`UsageStore` also keeps a block per harness: when a limit that stopped a turn resets. A reading can be 30 seconds behind the limit, so the reading alone would call a spent harness free. The next turn that harness finishes clears its block.

Verified on the real app with Haiku and GPT-6 Luna, in Ping-pong, with limits injected from the Debug menu. A Claude agent limited during a shell command finished its task on Codex in the same pane, and an agent on Codex went back to Claude and finished there. With both limited it said "Waiting for reset", kept the sleep assertion, and went on by itself within seconds of the earlier reset. It did the same when quit and relaunched mid-wait. Switch has only run against fakes.

That run found one bug the fakes couldn't: the brief led with the conversation's first request, so Claude redid a finished task and skipped the interrupted one. The brief now leads with what was asked since the last finished turn, and marks everything before it as background.

**Claude's limit is detected from a reconstructed fixture**: the real CLI against a local stand-in server, with fields seen in Claude Code's own session logs. No real limit has been seen in the stream yet. Codex's `usageLimitExceeded` is parsed from the generated schema of codex-cli 0.179.0, also without a real capture. Debug > Hit Claude Code's (or Codex's) Usage Limit injects one with a reset time: it stops that harness's running turns and blocks it until then.

### Decisions

- **In Switch, a task that has moved never moves back.** If the second harness runs out too, it waits for that harness's own reset, even when the first has room. The count starts again with the next turn that isn't a continuation.
- **The permission mode can only tighten.** Claude's accept edits becomes Codex's ask first, and stays that on the way back.
- **A message typed during a wait goes along when the task goes on**, also after a relaunch. Stop, `/clear` or turning the setting off ends the wait, and the message isn't sent.
- **A limit nobody can date is retried after 30 minutes.** That covers a limit with no window at 90% or more in the last reading, and a harness whose models don't load.
- **A conversation can't be rewound past a handoff**, because the new harness's session doesn't have that part.
- **The agent keeps its name**, so "Claude 1" can be running on Codex. The badge and the reply headers show the harness.

### Open items

- **Confirm Claude's limit in stream form.** On the next real one, compare the stream with `Fixtures/claude/usage-limit.jsonl`. Weekly and one-model limits are unseen too.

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

- **A filled `model_scoped` has never been seen**, so it is parsed by guess and ignored when it doesn't fit.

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

## M10: agent browser (branch `m10-agent-browser`, 2026-12-16)

`AgentBrowser` (a package target of its own, since `ParabolicKit` imports no UI) holds one `WKWebView` per agent and does what the `browser_` tools ask. `BridgeTool.swift` defines the tools, and `PageScript.swift` is the JavaScript they run, in a content world the page can't reach. The tests drive real web views against a small local server.

Verified on the real app. A Haiku agent and a Codex agent, told to "start a dev server and check the page title in your browser", did it through the bridge with their browsers hidden, and looked at a screenshot. Two agents signed in to one site stayed different users, also after a relaunch. A hidden page ran at 61 frames a second. Showing the browser kept the page's state, and the address bar, back, forward, reload, the failed-page view, and hiding and showing from the globe button and the File menu all worked. A page stuck in a script was replaced on screen and its process ended. With the main window closed the browser kept working, and reopening the app brought the window back. Not pressed: ⇧⌘B itself; its menu item was used.

### Decisions

- **A hidden browser lives in an invisible window.** WebKit stops animations and slows timers to about one a second in a page that isn't in a visible window. A transparent window counts as visible, so pages run at full speed. A pane borrows the web view and gives it back.
- **In "Ask first", accept edits and plan mode, a site not on this Mac needs approval**, once per site and conversation. A site is one host name, ignoring `www.`. Auto mode never asks.
- **One page per agent.** A link that wants a new window opens in the same one.
- **`browser_type` replaces a field's text**, and a trailing newline presses Return.
- **Screenshots go to a temporary folder**, and Claude gets a `Read` rule for its own, or "Ask first" would ask about each one.
- **A script gets 20 seconds.** If it blocks the page for good, the next page opens in a new web view.
- **Only web pages open.** Links to other apps are refused, as are downloads the agent starts, and the agent is told.

### Open items

- **Codex still picks another browser for "your browser"** when a global `AGENTS.md` names one: 9 of 9 runs on GPT-6 Luna, across four wordings. Haiku went from 0 of 3 to 4 of 4. A line in `~/.codex/AGENTS.md` saying that "your browser" in Parabolic means the `browser_` tools should settle it.
- **The browser's approval covers pages, not requests.** A script on an allowed page can still send data to other sites.

## M9: chaining (branch `m9-chaining`, 2026-12-16)

`ChainRouter` holds the chains and decides where a finished turn goes. `AgentStore` delivers the result through the same inbox `send_message` uses, so a busy target gets it when its turn ends and a quit doesn't lose it. Chains are saved in `workspaces.json`, each with its template. The arrow in an agent's header, or Agent > Send Output To, picks the targets; chips on both agents show the chain.

Verified on the real app with a Haiku agent chained to a Codex agent (Haiku stood in for the spec's Opus). Two finished turns went to Codex, the second after a relaunch. With a chain back, one message made five hops, and the sixth turn stopped with a notice. Unchecking the target in the File menu removed the chain and its chips. Not clicked: the pop-up menus in the pane header, which need full-screen control to open. The arrow's menu shows the same list as the File menu; the chip's "Show Agent" and "Stop Sending Output" are untested.

### Decisions

- **Chains and messages have no limit** (the user's call). The chip counts passes and has Stop Loop, and Settings has an optional cap.
- **Any message from the user starts the count again**, even one that steers a running turn.
- **After a usage reset, a turn another agent started waits for Continue.** A forgotten loop would otherwise use up every reset.
- **Stopped, failed and wordless turns aren't sent on.**

## M8: the bridge (branch `m8-bridge`, 2026-12-16)

`BridgeServer` listens on `bridge.sock` and speaks MCP. `parabolic-mcp` only names its agent on the first line and then copies bytes, so every tool is defined in `BridgeTool.swift` and done in `AgentStore+Bridge.swift`. The bridge tests run the real `parabolic-mcp` binary over a real socket.

Verified on the real app with Haiku and Codex agents. Claude, asked to "ask the Codex agent what files it changed", sent the question while Codex was mid-turn. It arrived when that turn ended, Codex answered with `send_message`, and both messages showed in both transcripts. Claude opened a diff pane on Codex's folder. A resumed Codex thread spawned a Haiku agent through an approval card, and the new agent did its task and messaged Codex back. Claude opened a page in its browser without changing the layout, and the globe button showed it. M7 was checked again by loading both `heavy-tools` captures into the app: every rule applied, and raw output restored everything through the split header's button and the menu command behind ⇧⌘R.

### Decisions

- **`spawn_agent` asks for approval in "Ask first".** So do messages to an agent in a looser mode and sites not on this Mac, on cards Parabolic raises itself. It starts a new process on the user's usage. The new agent gets its creator's permission mode.
- **`spawn_agent` requires `effort`** (the user's call, 2026-12-26), so the caller picks a level for the task. Levels differ by model, so the bridge checks it against the model's own list and names the levels it has. A model without any, such as Haiku 4.5, starts anyway and the answer says so.
- **An agent's browser is hidden until the user shows it** (the user's call), so `open_pane` with kind `browser` loads a page without opening a pane. The page loads at once and stays alive while hidden.
- **Messages waiting for a busy agent are saved with it**, and start a turn on the next launch if Parabolic quits first.
- **The diff and browser panes are minimal.** M11 and M10 build them out. The diff reloads when an agent in that folder starts or stops working, not on every file change.

### What the CLIs do

- **Codex merges a dotted `mcp_servers.parabolic` key** in a thread's `config` with the user's own servers.
- **Codex asks about MCP tools with `mcpServer/elicitation/request`**, not an approval request, and forgets "for session" answers, so `CodexHarness` remembers them.
- **In Codex's auto mode its reviewer judges `spawn_agent`** and no question reaches Parabolic.
- **Claude records its system prompt once per conversation.** A conversation started before M8 gets the tools, but not the instructions until it is compacted or cleared.

## M7: tool output filtering (branch `m7-output-filter`, 2026-12-15)

The rules live in `OutputFilter.swift` and run when a transcript is drawn; the session log stays raw. The `{}` button in the toolbar, or in a split pane's header, switches one pane to raw output, as does ⇧⌘R. The choice is saved with the pane.

Verified on the real app with a Haiku agent: five reads folded into one group, four task calls became one "Updated plan" line, and a noisy command showed its last 20 lines, then all of them. Raw output brought back every row and escape code, and survived a relaunch. The screen then locked, so the Codex check was a live Codex turn drawn off screen by the app's own pane views, filtered beside raw. Not clicked: the toggle in a split pane's header, and ⇧⌘R.

### What the CLIs do

- **Claude offers its to-do tools only on some models.** Haiku has them only with `CLAUDE_CODE_ENABLE_TODO_TOOLS=1` in the environment, which Parabolic doesn't set. M13's live checklist needs a decision on that. They are now `TaskCreate` and `TaskUpdate`, not `TodoWrite`.
- **Codex tracks goals, not plans.** No model offered here has `update_plan`, so `turn/plan/updated` was never captured and still shows as an unrecognized event. `thread/goal/updated` repeats with every token count; the parser keeps only changes of goal or status.
- **An active Codex goal starts new turns by itself** when a turn ends without finishing it.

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

## M5: notifications (branch `m5-notifications`, 2026-12-13)

Verified on the real app with Parabolic in the background. Finished and approval notifications appeared, titled with the agent name and showing its folder and status. Clicking one brought Parabolic forward and focused the right pane, in three cases: the agent already in a pane, the window closed (it reopens), and the window open (no second window appears).

### Open items

- **"Stopped" gives no reason**, because neither CLI sends one for an interrupt.
- **The click itself wasn't automated.** Computer use can't see or click notification banners, because macOS blocks the notification UI from it. The user clicked each one by hand. There's no automated test of the click path.

## M4: split panes and finish highlighting

Open items left after M4 (split panes and finish highlighting, branch `m4-split-panes`, 2026-12-13).

### Spec items not yet observed

- **Unfocused-pane approval card, approved by clicking.** The amber ring was verified. Clicking Allow on the card in an unfocused pane was not exercised.
