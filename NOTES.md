# Notes

Open items left after M4 (split panes and finish highlighting, branch `m4-split-panes`, 2026-12-13).

## Bugs to watch

- **Transcript can open blank in a short pane.** The lazy transcript's bottom anchor uses estimated row heights. Once rows are measured, the scroll offset can sit past the content. Single-pane mode has the same root cause: it opens slightly past the last row. A short split pane shows nothing until it is scrolled or focused. The current fix is in `TranscriptView`'s `onScrollGeometryChange`: when idle and at the bottom, it scrolls to the last row by id. That held across four launches, several window resizes and two off-focus turns. One earlier build with the same transcript code still showed a blank pane once. To debug, log `ScrollGeometry` (offset, visible rect, content and container size) to stderr, run the binary directly with `2> file`, and reproduce. Approaches that did not work: `defaultScrollAnchor(.bottom, for: .sizeChanges)`, scrolling to the bottom edge on geometry change, scrolling by id in `onAppear`, and clamping when the visible rect is past the content.
- **`make run` sometimes starts with no window.** It happens when the app is relaunched right after `pkill`. Running `open` on the app again brings a window up. There's also no "New Window" menu item, because `CommandGroup(replacing: .newItem)` removed it. Not investigated.

## Small gaps

- **"Finished" also labels failed turns.** `Attention.finished` covers `turnFailed` too, including turns cut off by quitting the app, which get marked unseen at launch. Consider a separate failed state with the error colour.
- **The unseen mark doesn't persist.** `AgentSession.hasUnseenResult` lives in memory only, so it is lost on relaunch.
- **⌘N no longer clears a typed new chat.** If the focused pane already shows an empty New Chat with the same folder, ⌘N changes nothing, so typed text stays.
- **Pane numbers follow the tree order.** A 2×2 built by splitting right, then down, then down from pane 1 numbers top-left 1, bottom-left 2, top-right 3, bottom-right 4. That isn't reading order.
- **Split sizes are fixed.** Panes always share space equally, with no draggable dividers.
- **The window menu shows tab commands.** "Show Previous Tab" and "Merge All Windows" appear. Turning off window tabbing would remove them.
- **The composer's focus heuristics are in AppKit.** In `SendingTextView.takeFocus`, the composer doesn't take the keyboard while a child window (a popover) is open, or when a click put the keyboard in another text view. A new kind of popup may need the same care.

## Spec items not yet observed

- **Unfocused-pane approval card, approved by clicking.** The amber ring was verified. Clicking Allow on the card in an unfocused pane was not exercised.
- **⌘W on the last pane.** The window-close fallback is untested.

## Testing

- **Use Haiku for test agents.** Claude 1, 2 and 3 in the local app state are on Haiku. Their transcripts contain test prompts.
- **Pre-test state backup.** `workspaces.json` from before M4 testing is at `/private/tmp/claude-501/s/923775003892/scratchpad/workspaces.backup.json`. That's a scratch folder, so it may be cleared.
