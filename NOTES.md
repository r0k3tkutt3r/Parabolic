# Notes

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
