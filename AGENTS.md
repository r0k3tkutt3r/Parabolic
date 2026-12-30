# Parabolic

A Mac app that runs Claude Code and Codex agents side by side. You may be running inside it: then the installed Parabolic is your host, and ending it ends you and every other agent.

## Running the app

- **`make dev` opens your build.** The copy is called Parabolic Dev, stays in the background, and has its own bundle ID and data folder for each checkout. It prints its pid, bundle ID and data folder. Run it again after a change to replace the copy.
- **Stop your copy by the pid `make dev` printed.** The process named `Parabolic` is the host. Leave it running.
- **`make run` and `scripts/install.sh` are the user's.** The first opens a build on the user's own data, the second replaces the installed app.
- Agents you start in the copy to test something spend the user's usage. Use Haiku for Claude and GPT-5.6-Luna for Codex.
- The copy starts with an empty scratch repo open, because the folder picker can't be used in the background. To add another folder, stop the copy, append `{"folder": "file:///path/to/repo/", "id": "<UUID>"}` to `workspaces` in `workspaces.json` in its data folder, and run `make dev` again. An edit made while it runs is set aside.

## Code

- `ParabolicKit` holds the logic, with tests, and imports no UI. `Sources/Parabolic` holds the views, which stay thin and don't branch on the harness for behavior.
- `project.yml` is the source of the Xcode project. `Parabolic.xcodeproj` is generated and ignored by git.
- Colors come from `ColorToken`, and motion goes through `Motion`, which turns it off when the user reduces motion.
- Every control works from the keyboard and with VoiceOver. Hover never holds the only copy of information.
- New fields in `workspaces.json` are optional when decoded, so existing files still load.
- `NOTES.md` records why things are as they are, and what the CLIs were seen to do. Search it before you change a feature, and add what you decided or found out.

## Done

A change is done when `make test` passes and you have seen it work in the copy `make dev` opens. Say which parts you didn't see. Tests that run the real CLIs are off unless `PARABOLIC_LIVE=1` is set, because they spend usage.
