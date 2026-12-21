# Parabolic macOS UI and UX audit

## Color and agent supervision · recommended direction

**Lead with Orbit Dark.** Give the user a near-black blue-gray work surface, a periwinkle accent for what they control, and a small moving band of light where they steer the focused agent. Keep the rest of the window still. When six agents run, the most obvious thing in the sidebar should be the one that needs a human.

This is the preferred direction for a new installation. It supersedes the teal choice in V04 for Orbit. The existing light studies remain useful layout references. The app currently starts in System appearance with Parabolic, regular glass and system motion (`Settings/AppSettings.swift`, lines 154–157). **No settings were changed.** Orbit is a proposal and a [loadable theme file](docs/ui-audit/Orbit.json). Its 24 light/dark pairs passed the app’s ThemeFile decoder. The additional selection, motion and layout treatments below require view changes.

![Orbit dark concept showing six agents with independent selection and work states](docs/ui-audit/orbit-running.png)

Compare [same scene without color movement](docs/ui-audit/orbit-static.png), [agent ready for review](docs/ui-audit/orbit-review.png) and [first launch](docs/ui-audit/orbit-launch.png). These are offscreen SwiftUI design studies with fictional sessions. They illustrate the target design, including proposed controls. Loading the JSON alone will recolor existing views.

### Why this palette

The current dark base is already good. Parabolic’s primary ink scores 15.29:1. The larger issue is that **working, selected and newly finished can all look teal**. In Theme.swift, accent and statusWorking are identical in both built-in themes. PaneGrid.Attention.finished uses accent, and the focused border uses that same accent at 45%. An agent can finish while another pane has focus. The two events should be easy to tell apart.

|Role|Orbit Dark|How to use it|
|---|---|---|
|Navigation and canvas|#0C0F16 · #11141C|Recess the sidebar slightly. Keep the transcript opaque and visually level.|
|Cards and composer|#191E2A · #1C2130|Lift interactive surfaces one step. Let the input sit above the transcript without a thick outline.|
|Code and inline code|#0C1018 · #252C3E|Recess large code blocks. Use the lighter inline fill sparingly to preserve the reading rhythm.|
|Primary, secondary and quiet ink|#E9EDF7 · #B6BFD2 · #98A5BD|Primary for work, secondary for context, quiet for timestamps and gutters. Control density through spacing and weight before lowering contrast.|
|Accent and selection|#A7B5FF · #252D45|Accent for primary actions, links and focus. Use a 3 pt leading marker on the selected row. The fill alone is only 1.41:1 against the sidebar. The marker is 6.95:1 against the fill.|
|On-accent ink|#11141C|Dark ink on a periwinkle button gives 9.38:1. White gives only 1.96:1. Inspect native tinted buttons in their rendered states.|
|Divider and stroke|#2B3344 · #353E52|Decorative separators only. The stroke is 1.72:1 against the canvas, too quiet to identify focus or a required control by itself.|
|Added and removed lines|#143126 · #371D29|Keep code ink stable, signs visible and line numbers readable. Avoid tinting unchanged context.|

### Agent states and motion

Use three independent cues. **Selection** identifies which agent receives typing. **Status** explains what each agent is doing. **Attention** identifies work the user has yet to inspect. Preserve the same order and icon vocabulary in the sidebar, pane header and inspector.

|State|Color and symbol|What stays visible|
|---|---|---|
|Idle or read|#98A5BD · neutral ring|Last useful task description. No glow.|
|Working|#70D9EF · activity ring|Specific verb such as “Running tests”. Only the focused agent gets the optional moving band.|
|Waiting on user|#FFC66D · hand, question bubble or plan icon|“Review permission”, “Answer question” or “Review plan”. Keep visible until resolved, even if the pane is focused.|
|Completed, unseen|#7BE1AF · check plus unread dot|“Ready to review” for actual reviewable work, otherwise “Finished”. Clear the dot on inspection.|
|Failed|#FF909A · exclamation circle|Brief cause and a path to details. Do not flash or paint the whole pane red.|

**Motion study** · [Play the one-pass composer preview](docs/ui-audit/orbit-motion.gif). The Gemini-inspired effect is deliberately local. Periwinkle, cyan and lavender drift along the top edge for about five seconds as work starts. The static comparison above is the fallback.

- Use a 2 pt strip with feathered ends and an approximately 18 pt falloff on either side at up to 20% opacity. Keep the strip out of text and tool output. Lavender #BB9BFF is decorative only. Never encode progress percentage with the drift.
- Run once on transition to working. Settle to a steady cue. Stop immediately on permission, question, plan, failure, completion, loss of focus or window deactivation. Do not replay for every token, tool event or focus change. Avoid simultaneous animation in ThinkingOrbs and PaneGrid for the same event.
- In Reduce Motion or the app’s reduced setting, omit the band entirely. In Increase Contrast or Reduce Transparency use opaque backing and a solid focus indicator. Respect inactive macOS window styling without hiding unresolved states.

### Worker assignments for macOS

|ID|Change|Acceptance check|
|---|---|---|
|K01 · Defaults|In Settings/AppSettings and ThemeLibrary, offer Orbit Dark first on clean installs with System and Light beside it. Keep previous users’ saved appearance, theme and custom JSON. Preserve a deliberate System choice even when the OS changes appearance.|Test clean install, upgrade, System switching and Settings preview. Defaulting to dark is a product preference. Apple’s normal expectation is following system appearance, so make changing it easy.|
|K02 · Focus|In PaneGrid, SidebarView and RootView, use the leading selection mark plus a clear keyboard focus ring. Retain native control focus and system highlight behavior. Give split panes one compact focused heading. Keep secondary panes legible.|With three panes, identify the keyboard target, a finished agent and a waiting agent in grayscale. Verify app activation, keyboard traversal and a custom macOS accent.|
|K03 · Attention|Derive one display state from actual pending cards and session state. Add a compact “Needs input · 2” filter above projects only when useful. Keep workspace ordering stable as states change. Allow keyboard navigation to the next pending request without deciding it.|With 12 agents across three projects, locate a hidden request, inspect it and return to the previous draft. No row jumps or focus theft when a turn ends.|
|K04 · Concurrent work|Keep the project or worktree name beside the focused title. When agents share a checkout, expose a text cue on the review surface. Keep provider identity neutral. Use status colors consistently across providers and reserve signed counts for the diff.|With two agents editing the same project and one in another worktree, distinguish the active checkout and what the diff includes. Avoid implying a green completed run proves tests passed.|
|K05 · Materials and motion|In StyledEnvironment and ComposerView, isolate the band to a small overlay. Keep the editor and diff solid, using glass for floating controls where it helps separate layers. Limit animation to the key window. Avoid a window-sized blur or a separate timer per agent.|Compare the two running studies. Profile with one and six agents. After settling or minimizing, verify no animation updates from the band. Test bright wallpaper, selected text and changing content underneath glass.|
|K06 · Token fixes|In Theme, add compatible roles for selection, on-accent ink and optional decorative gradient stops. Provide fallbacks for older themes. Address existing Parabolic and Paper contrast pairs separately. Start with gutters, secondary labels and Paper light status text.|Use the matrix below for regression tests. Verify actual enabled controls and labels on tinted, selected and translucent surfaces. Keep plus/minus signs, state text and symbols when color filters are enabled.|

### Contrast audit · solid sRGB tokens

Ratios to 1, computed from Theme.swift and the proposed JSON using the E1 formula. **Bold** means below 4.5 for normal text. These are candidate pairings, not all confirmed screen failures. Idle dots and meaningful non-text indicators use a 3:1 benchmark where required. Decorative lines have no such requirement. Parabolic dark misses on both diff gutters. Paper dark also misses on the composer placeholder. The idle token is weak in all four existing variants, though PaneGrid already uses tertiary text for idle labels.

|Foreground / background|Parabolic light|Parabolic dark|Paper light|Paper dark|Orbit dark|
|---|---:|---:|---:|---:|---:|
|textPrimary / surface|17.51|15.29|13.72|12.62|15.71|
|textSecondary / surface|6.63|7.40|5.40|6.38|9.97|
|textTertiary / surface|4.76|5.21|4.72|5.00|7.41|
|textTertiary / cardFill|4.55|4.88|**4.44**|4.56|6.71|
|textTertiary / sidebar|**4.44**|5.41|**4.28**|5.50|7.71|
|textTertiary / composer|4.92|4.73|4.96|**4.37**|6.45|
|textTertiary / codeBackground|**4.48**|5.45|**4.32**|5.50|7.66|
|textTertiary / diffAdd|**4.31**|**4.00**|**4.26**|**4.34**|5.65|
|textTertiary / diffRemove|**4.11**|**4.38**|**3.98**|4.58|6.17|
|accent / surface|5.04|9.98|**4.38**|5.84|9.38|
|accent / composer|5.21|9.06|4.61|5.11|8.17|
|statusWorking / sidebar|4.69|10.38|**3.97**|6.42|11.74|
|statusAwaiting / sidebar|4.52|11.57|**3.51**|8.38|12.37|
|statusError / sidebar|5.04|6.98|5.04|6.18|8.86|
|statusIdle / surface|**2.29**|**2.37**|**2.29**|**2.40**|7.41|
|statusFinished / diffAdd|**4.39**|8.19|**3.53**|6.23|8.84|
|statusError / diffRemove|4.67|5.65|4.69|5.15|7.08|
|statusFinished / surface|4.85|10.66|**3.91**|7.17|11.60|
|userBubbleText / userBubble|15.77|12.97|12.23|10.39|12.48|

**References** — [Apple Dark Mode](https://developer.apple.com/design/human-interface-guidelines/dark-mode) and [Color](https://developer.apple.com/design/human-interface-guidelines/color) inform appearance choice and semantic colors. [Apple Materials](https://developer.apple.com/design/human-interface-guidelines/materials) and [Motion](https://developer.apple.com/design/human-interface-guidelines/motion) inform the separation of controls from content and the restrained activity treatment. [VS Code’s Agents window](https://code.visualstudio.com/docs/agents/run/agents-window) is a reference for concurrent sessions and isolation. [W3C non-text contrast](https://www.w3.org/WAI/WCAG22/Understanding/non-text-contrast) informs the focus marker check. The palette, timing and workflow choices are Parabolic design proposals.

---

## Visual design brief for worker agents

**Design goal** — Give Parabolic the calm reading surface of a good Mac writing app and the information density of a code editor where it matters. At launch, the eye should go to the project choice. During a turn, it should go to the newest meaningful output. When a decision is needed, the request and its scope take priority.

Start with **V01–V06** for the largest visible improvement. Then apply V07–V16 across working states. The 43 existing usability and implementation findings follow this brief. The V items describe proposed visual changes. Dimensions are starting points in macOS points at default settings, subject to real text measurements.

### First launch · current and proposed at 820 × 520

![Current empty window with separate usage and token cards](docs/ui-audit/single.png)

The largest number on the current screen is a token total with no data. A saturated blue date filter draws attention to the bottom left. In the center, the only action that advances setup has the same pale treatment as a secondary control. The logo, folder button and composer each sit apart, so the user has to infer the order.

![Proposed empty window with a single teal Choose folder action and compact sidebar](docs/ui-audit/concept-start.png)

**What changed** — A short heading gives the mark a purpose. One teal button anchors the center. The sidebar explains where future work will appear, and its footer keeps detailed analytics one click away. The composer stays where it will be during the conversation. Once a folder is chosen, move emphasis to the message field and show the selected path near it.

### Active session · proposed at 1000 × 560

![Proposed agent session with grouped activity, answer, changes and persistent composer](docs/ui-audit/concept-active.png)

**Reading order** — The selected sidebar row and title identify the session. The last request occupies a quiet right-aligned bubble. A compact activity summary leads to the result. Changed files share one aligned list. The amber hand belongs to a different agent that needs attention. This lets the user notice it without mistaking it for a warning about the current result.

Both proposals are static SwiftUI design studies with fictional data. They show the content area, excluding macOS window controls. The tool summary, attachment affordance and review summary are proposed treatments. Preserve native window controls, actual provider capabilities and verified change attribution. Never manufacture a title, test outcome or file count to fill this layout.

### Worker 1 · Composition and identity

**V01 — Give first launch one focal point.** In `NewChatView` and `RootView`, group a 40–44 pt mark, 24 pt semibold heading, one sentence and a filled folder action. Leave 12–16 pt within this group and 20 pt before the button. Center it in the space above the composer. When recent projects exist, replace the welcome block with a compact “Recent projects” list and a secondary folder action. In splits remove repeated large marks first. **Check** that the first action is apparent at thumbnail size and the main column still feels centered with the sidebar hidden.

**V02 — Rebalance the sidebar.** In `SidebarView`, move the small brand lockup near the top beside New Agent, group projects below, and keep Settings in the footer. Replace the two always-visible analytics boxes with a single 40–48 pt disclosure row backed by `UsageMeter` and `TokenBurnCard`. Show a meaningful limit warning inline when needed. Keep the full meters and window picker available, including an option to leave them expanded. **Check** empty, populated and near-limit states. Empty usage must never become the strongest colored element.

**V03 — Set a consistent spacing rhythm.** In `Display.Layout`, use 4 pt for tightly related metadata, 8 for icon-to-label space, 12 for row insets, 16 for card padding and 24–32 between turns. Keep the existing 760 pt maximum column as the starting point. Align the assistant’s first letter, tool group, code block, review summary and composer outer edge to a shared leading guide. Reduce the current 28 pt side padding toward 12 pt as panes narrow. **Check** by drawing vertical guides over a long transcript. Indent only content with an actual parent.

**V04 — Give teal a defined job.** Build on Parabolic’s existing light accent `#0B7A70`, dark accent `#2DD4BF` and neutral backgrounds. Use a single solid accent for the most relevant action, a subtle tint for selection and restrained accents for links. Keep reading text neutral. Reserve amber for requests and warnings, red for failure, and green for success or additions. Keep the Paper palette independent. **Check** semantic roles in light, dark and grayscale. Dark teal controls may need dark foreground ink. Measure each actual pair using E1–E2.

### Worker 2 · Type, materials and controls

**V05 — Separate reading type from application labels.** In `Settings/AppSettings` and `StyledEnvironment`, use native system styles for chrome. Start with 13 pt medium agent names, 12 pt regular status, 13 pt semibold group titles and 18–20 pt semibold result headings. Keep the user’s chosen transcript and code fonts, with 14–15 pt prose and about 13 pt code at default. Avoid driving permission labels or sidebar captions from the transcript font multiplier. Use tabular digits for durations and counts. **Check** that changing prose to a decorative or very large font leaves the navigation visually stable and that interface sizing still works.

**V06 — Limit depth to elements that float.** Use the system sidebar material, a quiet opaque reading surface and one elevated composer. Start with an 18 pt composer radius, 14–16 pt message bubbles, 10 pt grouped content and 8 pt selection backgrounds. Reserve capsules for short state labels. Replace stacked borders, shadows and filled tiles with one separation cue per boundary. In solid mode use a hairline and a very soft composer shadow. **Check** over busy wallpaper and with Reduce Transparency. Text, diffs and code should stay steady as content scrolls behind controls.

**V07 — Make the composer read as one object.** In `Transcript/ComposerView`, align the prompt and control strip to a 16 pt inset. Group attachment, provider and model at the leading side. Separate permission scope with space and keep Send at the trailing edge. Use plain labels with consistent disclosure marks instead of a series of nested pills. Let active Send carry the accent. For narrow widths, move configuration onto a second line or into a labeled menu while retaining the scope. **Check** empty, typing, pending, streaming and steering states. Stop must stay in a predictable position when Send appears.

**V08 — Normalize symbols.** In `Components`, `PaneGrid` and `SidePanelView`, start with 13–15 pt regular SF Symbols in a consistent 20 pt optical column. Match symbol weight to adjacent text, align by visual center and keep hit regions larger than the glyph. Reserve colored tiles for exceptional states. Use the same icon for the same action everywhere. **Check** a row of folder, browser, diff, fork and settings controls at actual size for uneven apparent weight or baseline drift.

### Worker 3 · Conversations and code review

**V09 — Let answers lead.** In `TranscriptView`, `TranscriptRow` and `UserMessageRow`, keep incoming prose directly on the canvas. Use a lightly tinted outgoing bubble, approximately three quarters of the readable width for short prompts, with more width for pasted code. Keep 8–12 pt within one response and 24–32 pt before a new turn. Replace the fixed 80 pt leading spacer in narrow panes with proportional space. **Check** one-line prompts, a 30-line paste and a long Markdown answer side by side.

**V10 — Compress routine work into a readable timeline.** In `ToolSteps`, retain the existing disclosure behavior. Visually group consecutive successful low-priority steps under a summary such as “6 steps · 2 files changed · 38s” when those values are available. Use a thin connecting line, quiet icons and one active indicator. Keep errors, questions and pending permissions visible outside collapsed groups. **Check** a 20-step turn. The answer and any unresolved item should be easy to locate even when most steps are collapsed.

**V11 — Treat decisions as a distinct state.** In the approval, question and plan cards, use a small semantic symbol, a direct title, a readable scope line and one clearly separated action area. Use amber sparingly on the marker and heading. Keep broad grants visually secondary and all decision text complete. Avoid giving a risky action a default emphasis just for visual balance. **Check** against the existing 220, 320 and 560 pt examples below. The request should stand out from code output even when viewed without color.

**V12 — Make code and changes easy to scan.** In `MarkdownView` and `DiffPane`, align language and Copy on a shallow header, use tinted code surfaces and keep file paths on a consistent left edge. Right-align change counts using tabular figures with explicit signs. In a turn summary, group verified changed files behind one Review action. If only project-wide data is available, label it as such. **Check** long paths, mixed additions and removals, and a response containing code, a table and multiple files. Avoid a separate floating card around every row.

### Worker 4 · Multi-agent polish

**V13 — Distinguish focus from attention.** In `PaneGrid`, use a crisp focused header and a small persistent focus marker, quiet dividers between inactive panes and a labeled status symbol for attention. Reduce repeated brand marks, nested rounded frames and duplicate status labels in the title bar. **Check** a three-pane scene with a focused conversation, a completed turn and a waiting agent. Identify all three without relying on glow or hue.

**V14 — Give the inspector an internal hierarchy.** In `SidePanelView`, lead with the current project or agent. Group Changes and Browser as workspace tools, then separate agent actions with a single heading and gap. Align shortcuts in a trailing column. When there is no project, use a concise empty state instead of a column of seven faint commands. **Check** the [current inspector example](docs/ui-audit/root.png) against the new state at 280 and 320 pt widths.

**V15 — Make settings preview the product.** In `SettingsView`, lead Appearance with a small representative conversation showing body text, a code line, selection, a permission state and a diff. Group basic presets above advanced color editing. Keep form labels and value columns aligned across tabs. **Check** that a user can compare Parabolic and Paper without leaving Settings, and that the preview uses the actual theme tokens.

**V16 — Use movement to explain change.** Keep one active animation per region. Try 120–180 ms fades for hover and disclosure, a short ease-out for the composer changing height, and a single attention transition that settles into a static badge. Keep streaming text, code gutters and sidebar counts positionally stable. **Check** three simultaneous turns and Reduce Motion. No competing perpetual glows or layout jumps.

### Design rationale and acceptance

- [Nielsen Norman Group’s visual design principles](https://media.nngroup.com/media/articles/attachments/Visual-Design-Principles-Poster.pdf) inform the relative scale of the project choice and the grouping of related controls. [Apple’s layout guidance](https://developer.apple.com/design/human-interface-guidelines/layout) informs the shared margins and adaptive spacing.
- [Apple typography](https://developer.apple.com/design/human-interface-guidelines/typography), [color](https://developer.apple.com/design/human-interface-guidelines/color/) and [icons](https://developer.apple.com/design/human-interface-guidelines/icons) inform the separation of system labels, reading text and semantic emphasis.
- [Apple materials](https://developer.apple.com/design/human-interface-guidelines/materials), [sidebars](https://developer.apple.com/design/human-interface-guidelines/sidebars) and [toolbars](https://developer.apple.com/design/human-interface-guidelines/toolbars) inform the treatment of navigation, floating controls and content. [VS Code’s view guidance](https://code.visualstudio.com/api/ux-guidelines/views) provides a developer-tool reference for contextual actions and empty panes.

For each visual assignment, provide paired renders with identical content and dimensions. Include first launch, populated sidebar, long response, pending approval, split workspace and diff. Review at actual size for legibility and at 25% for visual hierarchy. Ask a reviewer to point to the next action, the focused agent and anything waiting for them. Record what they notice first. Keep the text, spacing and color decisions that make those answers clear.

---

## Existing usability and implementation audit

Reviewed 2026-12-18 at `8d259d3`. The central task is supervising several coding agents while keeping track of who is acting, in which repository, with what permission. Start with **A1, B1 and B2**. They cover unintended authorization and loss of work. Keep the existing native split view, per-agent context, selectable output, diff signs and reduced-motion support.

**Evidence boundary** — Source review, calculated contrast and offscreen native SwiftUI renders from the local Debug build. Computer Use failed to connect after launch and reset. The images below use NSHostingView with synthetic data, light appearance and solid composer surfaces. They establish layout at the stated sizes. They exclude window chrome, live focus, pointer interaction, VoiceOver and agent execution.

## Visual evidence

**C1 · Split layout clips both ends of the composer.** Compare [one pane at 820×520](docs/ui-audit/single.png) with [three at 820×520](docs/ui-audit/split.png). Below, two panes plus Tools at 960×520 leave about 180 pt each. The folder action reads “Cho…”, the model is an ellipsis and only part of the Send circle remains. The inspector occupies a third of the view even though every action is unavailable. Prioritize the composer over an empty inspector.

![Two narrow new chats and a disabled inspector](docs/ui-audit/root.png)

**C2 · Approval scope disappears.** At 220 pt all three action labels truncate. At 320 pt the session label still truncates. Compare the [560 pt reference](docs/ui-audit/card560.png). Use full-width stacked actions before any decision loses text.

![Approval at 220 pt](docs/ui-audit/card220.png) ![Approval at 320 pt](docs/ui-audit/card320.png)

**C2 · Working composer.** At 220 pt the model is reduced to a chevron and the permission label disappears. At 320 pt “A…” stands for “Ask first”. The [560 pt reference](docs/ui-audit/compose560.png) preserves all three labels. The [220 pt empty chat](docs/ui-audit/new220.png) has a similar issue before a session exists.

![Working composer at 220 pt](docs/ui-audit/compose220.png) ![Working composer at 320 pt](docs/ui-audit/compose320.png)

**D5 · Six-digit line numbers split into misleading fragments.** These renders use the LineRow implementation extracted unchanged from DiffPane, with its computed 53 pt gutter. At the 28 pt code setting, 123456 looks like two line numbers, 123 and 456. The same two rows grow from 34 to 124 pt.

![13 pt code setting](docs/ui-audit/diff13.png) ![28 pt code setting](docs/ui-audit/diff28.png)

**D9 · Markdown overflow.** Compare [220 pt](docs/ui-audit/md220.png) and [560 pt](docs/ui-audit/md560.png). The narrow view cuts through code and the table’s final column. Horizontal scrolling is implemented. Its discoverability needs a live check.

- **P1** risks unintended action, lost input, misleading state or blocked work. **P2** impedes a common task or accessibility. **P3** improves clarity or efficiency.
- **Rendered** means the pictured layout defect was reproduced offscreen. **Source** identifies a concrete implementation behavior. **Measure** gives calculated values. **Verify** means reproduce before changing code. **Proposal** means a workflow improvement that needs user validation.
- Each section is a worker assignment. Paths start at `Sources/Parabolic/Views` unless prefixed with `App/` for `Sources/Parabolic` or `Kit/` for `ParabolicKit/Sources/ParabolicKit`. File stems refer to Swift files. Each row ends with a pass condition.
- Coordinate A and B on composer input handling, C and D on compact layouts, E and F on diff colors. Land behavior tests before visual refinements. Keep permission and repository operations unchanged unless a ticket explicitly calls for a behavior change.

## A · Approvals and supervision

|ID and evidence|Where and what goes wrong|Change and acceptance check|
|---|---|---|
|A1 P1 Source|AgentView.pending, Transcript/ComposerTextView.approval key handling around lines 136–141, Transcript/ApprovalCardView. Empty input routes plain Return to the newest pending permission and Escape to denial. Neither visibility nor deliberate focus on that card is required. A second request can silently change the target.|Require explicit card selection before acting on a decision key. Otherwise reveal the pending request without deciding. Bind to its ID and invalidate on replacement or focus change. Test two pending requests, a scrolled-up transcript, IME composition and both send-key preferences. Update placeholder, hints and App/Settings/SettingsView together.|
|A2 P1 Source|Transcript/ApprovalCardView offers “Allow for session” uniformly. Kit/Claude/ClaudeControl.answer uses filtered suggestions, potentially empty. Kit/Codex/CodexHarness includes a tool-wide grant path. A user cannot infer what will run automatically next.|Expose the effective scope beside the action, including tool or rule and lifetime. Suppress unsupported grants. Test empty suggestions, a narrow rule and a whole-tool grant. The recorded decision must match the actual grant.|
|A3 P1 Source|Kit/Transcript maps questions, requested plans and tool approvals to awaitingApproval. SidebarView.detail and PaneGrid.Attention describe all as approval.|Derive a pending-action summary from unresolved cards. Use “Answer question”, “Review plan” or “Review permission” with a count for multiple requests. Check sidebar, pane, toolbar and notification agreement. Selecting the summary should reveal the right card.|
|A4 P2 Source|Transcript/ApprovalCardView and QuestionCardView collapse past decisions into a single truncated CardRecordLine. The full command or multi-part answer is hard to audit later.|Reuse the expandable recorded-plan pattern. Verify a long command, two answers and a denial remain selectable after reopening, without live decision buttons.|
|A5 P1 Source|ChainControls toggles persistent forwarding directly. Kit/AgentStore.chain and sendOn forward future completed turns. Similar agent names and identical folder basenames can hide a cross-project destination.|Before enabling, show source → destination, distinguishing paths, future-turn scope and how to stop. Make cross-project routing explicit. Test duplicate names, next-turn delivery and disconnect using synthetic messages.|
|A6 P2 Source|SidebarView removal dialog mentions conversation deletion only. Kit/AgentStore.removeAgent also disconnects the session and removes routes.|Include active work and affected links when present. Verify cancel preserves both and idle unlinked agents get a short dialog.|
|A7 P2 Source|Transcript/PlanCardView promises nothing changes until approval. ApprovalCardView says nothing runs. Other agents in the workspace can still act.|Scope copy to this plan or tool request. Confirm each card identifies the paused action even with a second agent working in the same folder.|

## B · Drafts, input and recovery

|ID and evidence|Where and what goes wrong|Change and acceptance check|
|---|---|---|
|B1 P1 Source|Transcript/ComposerView stores text and attachments locally. PaneGrid uses a new PaneIdentity when content changes. RootView selection replaces that subtree. AgentView’s ComposerDraft also lives inside it.|Own unsent input by agent and give each unsent new chat its own identity. Type, attach, switch A → B → A and split or rearrange. Restore only A’s input and caret. Clear on successful submission. Avoid persisting sensitive drafts to disk by default.|
|B2 P1 Source|Transcript/UserMessageRow → AgentView → Kit/AgentStore.rewind immediately rewinds conversation state. ComposerView.restore replaces the current draft. The action does not roll back files.|Preserve the displaced draft and offer recovery or preview the affected turns before applying. State that files stay changed. With a nonempty draft and attachment, cancel must leave both intact. Verify earlier and first-turn rewinds.|
|B3 P2 Source|UserMessageRow creates Rewind only on hover. SidebarView.WorkspaceHeader makes the plus invisible until hover.|Provide a focus-visible message action and keyboard-accessible project action. Verify both without moving the pointer and ensure VoiceOver names the affected message or project.|
|B4 P2 Source|NewChatView.canSend requires a model. With a folder and empty catalog/default the prompt invites input while Send stays disabled.|Distinguish loading, unavailable model and missing folder. Give an appropriate recovery action. Test delayed and empty catalogs, then restore the catalog without losing input.|
|B5 P2 Source|ComposerView and Kit/Slash/AgentSession+Slash treat an apparent slash command with an attachment as ordinary message content. Suggestions disappear without explaining why.|Show “Sending as a message with attachments” for recognized commands in this state. Removing the last attachment must restore command behavior.|
|B6 P2 Source|ComposerView.fileIndex loads on folder identity. A file created or renamed by an agent during the chat can remain missing or obsolete in @ suggestions.|Refresh on relevant changes or when opening suggestions, with cancellation. Create, rename and delete a file during one chat. Results must follow the current folder and never leak across chats.|
|B7 P2 Source|Transcript/TranscriptRow.failure shows “Turn failed”, the first line and expandable raw detail. No recovery action is provided there.|Map known errors to an actionable explanation and retain copyable detail. Offer to restore input for review when safe. Test missing CLI, rejected authentication and interrupted runs. Never replay side effects automatically.|
|B8 P2 Verify|Transcript/QuestionCardView stores partially completed answers in local state. The custom answer field requests focus on appearance.|Fill half a question, switch sessions and return. Check that answers survive and background panes cannot steal focus. If needed, key drafts by session and question and focus only after deliberate interaction.|

## C · Window, navigation and density

|ID and evidence|Where and what goes wrong|Change and acceptance check|
|---|---|---|
|C1 P1 Rendered|RootView permits 960 pt with inspector. A 220 pt sidebar and 280 pt inspector leave roughly 460 pt before insets. PaneGrid divides equally with zero minimums and clips. Two side-by-side agents can each get about 220 pt.|Test the smallest window with both panels and two agents. Respect content minimums, offer resizing or collapse optional chrome before clipping. Ensure Stop, Send, permission scope, pane close and all approval actions remain reachable.|
|C2 P1 Rendered|Transcript/ComposerView hides only its send hint at narrow widths. ApprovalCardView puts three decisions in one row. Composer suggestions extend upward beyond the field.|Use adaptive rows or a labeled overflow menu for secondary controls. Stack decisions when needed. Test long model names, large fonts, checklists and suggestions in a short split. No hidden choices or overlapping click targets.|
|C3 P2 Source|NewChatView.ProjectPicker shows only lastPathComponent, puts paths in help and can preselect the last workspace. SidebarView also relies on path help.|For colliding names show the shortest unique parent path and expose selection semantically. Verify two projects named “app” can be distinguished before sending using keyboard alone.|
|C4 P2 Verify|PaneGrid.ringColor uses accent at 45% for focus and the same accent at full strength for unseen completion. PaneHeader drops status text in compact mode.|Give focus and pending attention distinct shapes or text. Verify the next keyboard recipient and completed pane are recognizable in grayscale, with reduced motion, in a three-pane layout.|
|C5 P2 Source|RootView shows context and status for the focused agent while PaneHeader repeats them in splits. Toolbar chains already avoid this duplication.|Keep one authoritative status per pane and reserve the toolbar for global actions or a clearly labeled focused summary. Verify compact widths retain a useful project title and side-panel toggle.|
|C6 P2 Proposal|SidebarView lists every session by workspace without a filter. Identifying one blocked agent among many requires scanning.|Try a searchable agent/project list with a needs-input filter. With 50 agents, reach one by name or pending state and clear the filter without changing selection.|
|C7 P3 Source|ParabolicApp and SidebarView use “New Agent” while PaneGrid uses “New chat”. NewChatView creates the agent on first send.|Choose a consistent creation label or explicitly explain the transition. Verify menu, toolbar, empty pane and first-send behavior agree.|
|C8 P2 Source|SidePanelView disables several tools without a specific reason, including Fork during a turn and agent tools in an empty pane.|Show the missing prerequisite beside the disabled group or in an accessible hint. Check empty chat, working agent, one agent and multiple agents.|

## D · Reading and reviewing changes

|ID and evidence|Where and what goes wrong|Change and acceptance check|
|---|---|---|
|D1 P2 Source|Transcript/TranscriptView correctly pauses following when the reader scrolls away. There is no visible way to catch up or tell how much arrived below.|Show “Jump to latest” with a new-output cue while detached. Use the Debug synthetic transcript, scroll up, append output and confirm position stays stable until activation. Resume following afterward.|
|D2 P2 Proposal|TranscriptView has no transcript-wide Find across lazy rows. A long session makes old decisions and file references hard to retrieve.|Add focused-pane Find with next, previous, count and no-results feedback. Search data beyond mounted rows. Verify matches in the first and last of 2,000 messages and preserve the draft.|
|D3 P2 Source|DiffPane.content renders clear pixels during first load. Refresh retains old results without a visible busy state. Failure shows a raw error description.|Show delayed loading feedback, mark refreshing content and distinguish non-repository from unreadable folder. Verify slow loads, empty trees, failures and retry without flashes on fast loads.|
|D4 P2 Source|DiffPane.revealPending leaves a missing path pending indefinitely. DiffList scrolls on selection change only. Clicking the same file after scrolling away may do nothing.|Treat each reveal as a request. After a fresh load report a missing target and retire the request. Test repeated clicks, a reverted file and later unrelated edits without unexpected jumps.|
|D5 P2 Rendered|DiffRow.gutterWidth assumes 7.5 pt per digit while LineRow uses configurable code typography. Hunk labels have a single-line limit.|Measure with the active font. Show full hunk context on demand. Verify six-digit line numbers, long function names and large monospaced text in the inspector.|
|D6 P2 Verify|DiffPane switches below 621 pt to a 150 pt file list above the diff. In short panes the list can consume most review space.|Allow the list to collapse or resize while keeping the current path visible. At 320 pt wide and half window height, verify a reviewer can switch files and read a multi-line change.|
|D7 P2 Proposal|DiffPane displays the working tree for a folder. Following an agent edit into that view can suggest every listed edit came from that agent.|Label the scope “All uncommitted changes” and highlight the requested file. Test two agents and a manual edit in one repo. Avoid claiming authorship from a path match.|
|D8 P3 Proposal|DiffList is one continuous stream with file navigation but no next/previous hunk action.|Provide keyboard hunk navigation and current file context. Test a file with ten hunks and a second file. Navigation must not modify Git state.|
|D9 P3 Rendered|Markdown/MarkdownView.HorizontalOverflow shows partial words at the trailing edge of narrow code blocks and tables without a persistent overflow cue in the render.|Check with automatic scrollbars and a mouse. If overflow is hard to discover, add a subtle edge cue only while content remains offscreen. Verify keyboard scrolling, access to the last column and exact code copying.|

## E · Visual hierarchy and accessibility

**Measured light-theme pairs.** Values use opaque sRGB tokens in App/Settings/Theme.swift, lines 149–202. For each channel normalized to 0–1 use c/12.92 below 0.04045, otherwise ((c+0.055)/1.055)^2.4. Combine linear channels with weights 0.2126, 0.7152 and 0.0722. Divide lighter luminance plus 0.05 by darker plus 0.05. Use unrounded results for decisions. The [W3C normal-text benchmark](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum) is 4.5:1. These are token comparisons, not measurements of composited glass or a native compliance finding.

|ID and evidence|Where and what goes wrong|Change and acceptance check|
|---|---|---|
|E1 P2 Measure|DiffPane uses textTertiary for hunk headers and line numbers. Against codeBackground, diffAdd and diffRemove respectively, Parabolic scores 4.48, 4.31 and 4.11. Paper scores 4.32, 4.26 and 3.98.|Choose stronger secondary ink specifically for these surfaces. Unit-test all six pairs at ≥4.5 and repeat in dark mode. Preserve the existing plus and minus signs.|
|E2 P2 Measure|Paper light on solid sidebar, SidebarView.AgentRow working text and awaiting text score 3.97 and 3.51. UsageMeter high utilization uses the same awaiting color. The critical state gets weaker precisely when attention is needed.|Separate text colors from decorative fills or use primary text plus a colored symbol. Verify solid pairs at ≥4.5 and inspect glass over light and dark wallpaper.|
|E3 P2 Verify|Transcript/ComposerView uses symbol-only Stop and Send with help text. The semantic action changes to Steer during work. NewChatView selection uses a checkmark image.|Inspect spoken names and states. Provide explicit dynamic labels and selected traits where missing. Test Send, Steer, Stop, disabled Send and project choice without seeing the screen.|
|E4 P2 Verify|PaneGrid close is 18×18 pt with 40% opacity when inactive. Transcript/AttachmentChip removal is 16×16 pt. BrowserPane controls are 20×22 pt.|Keep symbols compact but enlarge hit regions where testing shows misses. Aim for at least 24 pt as a project target where space allows. Verify edge clicks, focus rings and separation from adjacent targets.|
|E5 P2 Verify|App/Settings/SettingsView fixes width at 580 and uses tab-specific heights up to 620. PaneHeader fixes height at 32. SidebarView mixes system fonts with themed captions.|Exercise the largest interface and transcript settings, long names and a short display. Make forms scroll to the final setting and allow headers to grow where clipping occurs. Keep code and UI scaling independent.|
|E6 P2 Verify|TranscriptView streams frequent row changes while PaneGrid animates attention. There is no explicit announcement strategy in those views.|Test with VoiceOver. Announce a new blocking request or completion once with agent identity, without speaking every token or moving editing focus. Confirm reduced motion leaves a persistent static signal.|

## F · Browser, preferences and feedback

|ID and evidence|Where and what goes wrong|Change and acceptance check|
|---|---|---|
|F1 P2 Source|BrowserPane.BrowserBar.open sets isRefused on invalid input. Only the foreground color changes. Blur restores the old address.|Provide a short textual explanation and valid example. Preserve rejected input for correction until cancel. Test invalid input, correction and Escape with color differentiation disabled.|
|F2 P2 Source|App/Settings/ThemeLibrary.write, reload and moveToTrash suppress I/O or decoding failures. A broken custom theme can disappear from the list without explanation.|Keep the last valid theme, identify the affected file and expose retry or reveal. Test malformed JSON, a failed save and failed trash using disposable files. Never indicate success on failure.|
|F3 P2 Source|App/Notifier.init requests notification access at initialization, before the user has experienced background work.|Explain the benefit at first relevant use and request from an explicit opt-in. Verify fresh install, denial, existing authorization and the Settings recovery link. Preserve foreground suppression.|
|F4 P2 Source|UsageMeter.WindowRow substitutes 0% after the reset time even without a new reading. Usage elsewhere may have already occurred.|Show “Reset · awaiting update” or mark the value as estimated. Verify the displayed and spoken values with stale, just-reset and fresh readings.|
|F5 P3 Proposal|App/Settings/SettingsView exposes many raw theme tokens. A user can create unreadable text without a warning.|Preview representative chat, code, approval and diff content beside edits. Warn on low-contrast pairs without blocking custom themes. Verify reset and duplicate still work.|

## Research applied

- [Apple split views](https://developer.apple.com/design/human-interface-guidelines/split-views) and [materials](https://developer.apple.com/design/human-interface-guidelines/materials) inform C1–C5 and E2. Protect working space first. Keep navigation visually distinct and check actual backgrounds before adding translucency.
- [Apple keyboards](https://developer.apple.com/design/human-interface-guidelines/keyboards/), [buttons](https://developer.apple.com/design/human-interface-guidelines/buttons) and [alerts](https://developer.apple.com/design/human-interface-guidelines/alerts) inform A1, A6 and B2–B3. Make keyboard targets predictable, label consequences and reserve interruptions for decisions that merit them.
- [Apple accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility) and [W3C focus visibility](https://www.w3.org/WAI/WCAG22/Understanding/focus-visible) inform C4 and E1–E6. Check focus separately from selection, activity and completion. Use native accessibility inspection alongside color calculations.
- [Microsoft Research human–AI interaction guidelines](https://www.microsoft.com/en-us/research/blog/guidelines-for-human-ai-interaction-design/) and [VS Code agent concepts](https://code.visualstudio.com/docs/agents/concepts/agents) inform A1–A7. Make automation scope, permission, correction and interruption understandable where decisions happen.
- [VS Code agent change review](https://code.visualstudio.com/docs/agents/run/review-code-edits) informs D4 and D7–D8. Preserve the connection between a reported edit and the diff being reviewed. Parabolic’s working tree can include other work, so any future undo operation would require separate attribution design.
- [Nielsen Norman Group usability heuristics](https://media.nngroup.com/media/articles/attachments/Heuristic_Summary1_A4_compressed.pdf) and [Apple progress indicators](https://developer.apple.com/design/human-interface-guidelines/progress-indicators) inform B4, B7, D1, D3 and F1–F4. Show what changed, retain user work and give a concrete path out of failure.

## Verification handoff

1. Reproduce against the current checkout. Record build, macOS version, theme, actual window size, pane arrangement and input method. For **Verify** rows, close as unreproduced with evidence if the existing behavior passes.
2. Use disposable projects, mock approvals and synthetic transcripts. Avoid sending real prompts or authorizing commands to exercise UI. Run `make test` for Kit changes and build the native app for view changes. Package tests alone cannot establish native layout or focus behavior.
3. Cover 820×520 without inspector, 960×520 with inspector and a roomy desktop. Test one pane, horizontal and vertical splits, both built-in themes in light and dark, solid and glass, large text, keyboard navigation, VoiceOver, Increase Contrast, Reduce Transparency and Reduce Motion.
4. For each resolved ID record before/after behavior, regression test or repeatable manual steps and any remaining limitation. Verify no regression in scroll anchoring, keyboard routing, draft isolation or permission scope. Use Rocket for browser checks. Repeat the rendered cases in a live window, including glass and dark appearances.
