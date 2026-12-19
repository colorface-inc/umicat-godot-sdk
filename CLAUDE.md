# CLAUDE.md — umicat-godot-sdk

The Godot client for an umicat AI service (umicat-design ADR-069, phase 2).
One file does the work: `addons/umicat_ai/umicat_ai.gd`, the `UmicatAI`
autoload. The server half is game-manager's `/ext/v1/ai-services/{id}/*`
(its CLAUDE.md, "The external API").

## Rules it encodes, each from a measurement

- **`Steam.run_callbacks()` every frame**, by default. In the PoC the ticket
  callback never arrived with `steamInitEx(..., true)` alone.
- **Use the GodotSteam GDExtension**, not the prebuilt GodotSteam editor: the
  4.7.2 module build initialised and reported ownership but
  `getAuthTicketForWebApi` returned handle 0 and no callback (PoC, 2026-12-10).
- **A ticket is exchanged once** (the server refuses a second use; Steam would
  not), then cancelled. A ticket dies with the process.
- **Concurrent first calls share one sign-in** (`_signing_in` + a signal).
  Without it two calls exchange two tickets — tested.
- **401 → one fresh ticket, one retry.** Not more: a second 401 means the
  server will not accept this player, and looping would burn tickets.
- **Steam is reached through `Engine.get_singleton("Steam")`**, never the bare
  `Steam` identifier, so a project without GodotSteam still parses and gets
  `steam_unavailable` instead of a script error.
- **Never throws**: every path returns `{ok, ...}` or `{ok: false, error}`.
- **The developer path is editor-only, by construction.** `dev_token()`
  returns "" unless `OS.has_feature("editor")`; the token comes from
  `UMICAT_DEV_TOKEN` or `user://umicat_dev_token` (the plugin's Tools menu),
  never from `res://`, so it is neither committed nor exported. It is a umicat
  PAT sent to `/dev/session`; a bad one is `unauthorized`, never a silent
  fall back to Steam.
- **Drafts and fake replies ride query parameters** (`?playbooks=draft`,
  `?fake=1`) added by `_dev_query` ONLY in a dev session; the server refuses
  both for a Steam token anyway. `fake_replies` outside a dev session fails
  locally with the fix in the message rather than reaching the server's 403.

## Verifying

`umicat-infra/playwright/ai-service-godot-sdk-e2e.mjs` (needs the Steam client
signed in and GodotSteam in `addons/godotsteam/`, which is gitignored): it sets
up an AI service on prod and runs `tests/sdk_test.tscn` in phases: a (Steam),
dev (a PAT, Steam never started), dev_bad, b (the per-player cap). The first
version passed 2026-12-10, 25/25. Reverse-verified: with the 401
retry and the shared sign-in removed, three claims fail.

Not yet done: the example scene run by hand in the editor, a launch from the
Steam library, Steam Deck (ADR-069 layer 4, waits on umicat's own AppID), and
the Asset Library listing. The headless Godot process aborts on exit (code 134)
after Steam is initialised; it does not affect results.

## Reply flags

`act` / `task` / `complete` return the server's body as is, so `truncated:
true` (the reply stopped at `maxTokens`, server ADR-074 D10) reaches the game
with no code here; it is documented on the three functions.

## Releasing

Public, installed by copying `addons/umicat_ai/`. The version is in TWO places:
`VERSION` in `umicat_ai.gd` (sent as the User-Agent) and `version` in
`addons/umicat_ai/plugin.cfg`. Tag `vX.Y.Z` and update the docs page
(umicat-docs `godot.mdx`) if a feature names a minimum version.

**Check `plugin.cfg` is not empty before tagging.** 0.2.0 (2026-12-16) shipped
it as a zero-byte file, so the plugin could not be enabled in Project Settings
→ Plugins, and no test caught it. Restored in 0.3.0 (2026-12-19).
