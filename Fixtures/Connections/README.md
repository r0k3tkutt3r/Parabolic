# Connection captures

Claude Code 2.1.357 and codex-cli 0.179.0, checked on 2026-12-23. Each JSONL line is one response or event. Names, paths, addresses, tokens and OAuth state are examples. Codex config replies retain only the relevant servers and origins.

| Operation | Claude | Codex app-server |
|---|---|---|
| List | After `initialize`, `mcp_status` returned pending, connected, disabled, failed and needs-auth. A plugin server had scope dynamic and source plugin. | `mcpServerStatus/list` returned a tools dictionary. Without a thread, runtimeStatus was null even when connected. `config/read` supplied enabled, transport and origins. A trusted project server needed a thread in that folder for status. |
| Add and remove | `mcp add-json sample - --scope local` read stdin. `mcp remove sample --scope local` removed it. | `config/value/write` replaced a server with its definition or removed it with null. A project file write returned configLayerReadonly. The live test used a disposable user config. |
| Toggle and reconnect | `mcp_toggle` with serverName and enabled persisted across sessions. `mcp_reconnect` returned success. | Writing the enabled key and calling `config/mcpServer/reload` changed the running thread. An added server answered a tool call. A disabled one rejected calls. |
| Sign in | `mcp login --no-browser` required a terminal. `mcp_authenticate` with noBrowser returned authUrl and a local callback port. Keep the process alive for the redirect. | `mcpServer/oauth/login` returned authorizationUrl and loginId. Both tests used a local OAuth challenge and stopped before browser consent. |
| List and inspect plugins | `plugin list --json --available` returned installed and available arrays. `plugin details` could not inspect an uninstalled plugin. | `plugin/list` and `plugin/installed` grouped plugins by marketplace. `plugin/read` listed skills, hooks and MCP servers. |
| Install and remove | `plugin install --json` refused a command source, then installed with the returned shownCommand.sha256 passed to `--accept-command`. `plugin uninstall --json` removed it. | `plugin/install` accepted marketplacePath and pluginName. `plugin/uninstall` accepted pluginId. |
| Toggle plugin | `plugin disable` and `plugin enable` changed the installed list. | Writing `plugins."<pluginId>".enabled` changed both plugin lists. |
| Apply to running agents | The existing session did not automatically see a server add or removal. An explicit `reload_plugins` picked up a new command and a newly added server. The page's separate process cannot reload a running Claude harness. | A running thread saw the installed plugin's server. Disabling hid it from inventory, but a direct tool call still succeeded after reconcile and reload. Uninstall made it unavailable. Treat plugin changes as applying to new conversations. |

Claude's line 20 is a top-level `command_lifecycle` event from a saved conversation. It carries bookkeeping for a command already represented in the transcript. Line 21 is a `system/ui_log` event, one `$.ui.log` line from a mod. The CLI shows it dimly under the mod's name and doesn't send it to the model or save it in the transcript. Line 22 is a plugin install refused after its command was accepted: the same `sha256` comes back.

## When a list is complete

**Claude** adds a claude.ai account's servers after the session starts. In eight runs on 2026-12-23 without hooks, `mcp_status` first listed 4 servers with none pending, then 15 between 0.1 and 0.2 seconds later, 12 of them from claude.ai and all added at once. The last one stopped pending about 1.3 seconds after the first reply. No event or field says that they are still to come, and with claude.ai servers turned off the first reply looks the same. The manager therefore asks until nothing is pending and the names have stayed the same for a second, for at most 8 seconds. Hooks hide the gap, because `initialize` waits for them.

A session leaves out a plugin's server when a claude.ai one has the same address. `claude mcp list` shows both.

**Codex** leaves a plugin's servers out of `config/read`, and `mcpServerStatus/list` doesn't say whether one is enabled. A disabled server has neither `serverInfo` nor `toolsError`. Good, crashing, missing and slow servers each had one of them. `codex_apps` has no config and no plugin: it is Codex's own link to the account's ChatGPT apps, and `codex mcp list` leaves it out.

## Repeat the checks

`make test` replays the captures. From `ParabolicKit`, run `PARABOLIC_LIVE=1 swift test --filter LiveConnectionTests` for the two installed CLIs. The live tests use disposable homes and local marketplaces, put a failing `security` stub first on PATH, and compare the managers with the CLIs' own lists. They sample process arguments during each add. They do not open the app, send a model prompt or complete OAuth.
