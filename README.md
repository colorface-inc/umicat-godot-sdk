# umicat AI for Godot

Characters in your Steam game that talk and act, written as **playbooks** in a
[umicat](https://umicat.ai) AI service. No model key ships in your game, players
need no account, and you set the budget.

```gdscript
UmicatAI.configure("<your AI service project id>")

var r := await UmicatAI.act({
    "playbook": "suspect",
    "observation": {"room": "lobby", "clues_found": 2},
    "history": [{"from": "player", "text": "Where were you at midnight?"}],
    "actions": [{"name": "confess", "description": "Admit the truth", "args": {"to": "string"}}],
})
if r.ok:
    $Dialogue.text = r.say          # what the character says
    for a in r.do: _try(a)          # actions it chose — your game decides if they happen
elif r.error.code in ["budget", "limited"]:
    $Dialogue.text = "..."          # quiet for now; never crash on these
```

## Install

1. Godot **4.4+**. Install **GodotSteam** (the *GDExtension* one) from the Asset
   Library, and initialise Steam the way you already do (`steamInitEx`).
2. Copy `addons/umicat_ai/` into your project and enable **umicat AI** in
   Project Settings → Plugins. That registers the `UmicatAI` autoload.
3. In umicat: create an **AI service**, write and **release** its playbooks, then
   **Dashboard → Steam access**: turn it on, enter your game's AppID, a
   publisher Steam Web API key, a monthly budget and a per-player daily limit.

## What it does for you

- **Sign-in.** On the first call it asks Steam for a Web API ticket (identity
  `umicat`), exchanges it once for a ~15-minute token and reuses that. Calls made
  together share one sign-in. `await UmicatAI.sign_in()` does it early, if you want.
- **Expiry.** A token is renewed before it expires; if the server refuses one
  anyway, the SDK gets a fresh ticket and retries the call once.
- **Steam callbacks.** It calls `Steam.run_callbacks()` every frame — tickets never
  arrive without it. Set `UmicatAI.drive_steam_callbacks = false` if your game
  already does.
- **Never throws.** Every call returns a Dictionary: `ok` and the answer, or
  `ok == false` and `error = {code, status, message}`.

| `error.code` | Meaning |
|---|---|
| `steam_unavailable` | GodotSteam missing, Steam not running/signed in, or no ticket |
| `not_configured` | `configure()` not called |
| `unauthorized` (401) | refused even with a fresh ticket |
| `forbidden` (403) | Steam access is off, or this player does not own the game |
| `not_found` (404) | no such service, or that playbook is not in the release |
| `conflict` (409) | nothing released yet |
| `budget` (402) | your monthly budget or credits are spent |
| `limited` (429) | rate limit, or this player's daily limit |
| `bad_request` (400), `steam_key` (502), `timeout`, `network`, `server` | |

**Tasks** are the game's one-shot text jobs — name an item, classify what the
player typed. The prompt is a file in your AI service project
(`public/tasks/<name>.md`); the game sends its name and its variables:

```gdscript
var t := await UmicatAI.task("name_item", {"rarity": "rare", "level": 12, "theme": "frost"})
if t.ok:
    label.text = t.text
```

A value that does not fit what the task declares comes back as `ok: false` with
`error.status == 400` and a message naming the variable. See
[Tasks](https://docs.umicat.ai/en/docs/ai-service/tasks).

`UmicatAI.complete({"prompt": ...})` sends a prompt written in the game. A
released game is refused (403) unless the project's owner turned on *Accept
prompts written in the game*; it always works from the editor with a developer
token, which is how a prompt is tried before it becomes a task.

## Developing without Steam

Running from the Godot editor, the SDK can sign in as **you** instead of asking
Steam — no Steam client, no `steam_appid.txt`:

1. Create an access token at umicat.ai → Settings → Access tokens.
2. Either set the environment variable `UMICAT_DEV_TOKEN`, or paste it into
   **Project → Tools → umicat AI: Developer token…** (kept in this machine's
   `user://` for the project — never in the project folder or in git).

Only an **editor build** reads it. An exported game ignores the token and always
signs players in through Steam, so a token left on your machine cannot ship.
Your calls count as one player against the AI service's per-player daily limit
and its monthly budget, which must be set (Dashboard → Steam access) even before
you have an AppID. `UmicatAI.is_dev_session()` tells you which path you are on.

In a developer session:

- **Drafts.** Calls use the playbooks as they are in the workspace right now —
  edit in umicat, run again, no release needed (not even a first one).
  `UmicatAI.use_drafts = false` tests the release instead.
- **Fake replies.** `UmicatAI.fake_replies = true`: the server still checks your
  token, the playbook name and the request, then answers
  `[fake reply · suspect] You said: …` instead of calling a model — free, and
  never stopped by the budget. If you declared actions, the first one comes back
  with an example argument of each type, so your action-handling code runs too.

A player on Steam always gets the release and a real answer.

## Testing before you have your own AppID

Use Valve's test app **480**: `steam_appid.txt` containing `480`, and 480 in
Steam access. Ownership is not checked for 480, so keep that project's budget
tiny. A Steam ticket stops working when the game process exits.

## This repository

`project.godot` here is the SDK's development project: `example/` (type a line,
the character answers; `UMICAT_PROJECT=<id>` or edit `PROJECT_ID`) and
`tests/sdk_test.tscn`, which umicat runs against production with a real Steam
client (`umicat-infra/playwright/ai-service-godot-sdk-e2e.mjs`). GodotSteam is
not committed — install it from the Asset Library to run either.

## License

MIT — see [LICENSE](LICENSE). A copy ships inside `addons/umicat_ai/`, so it travels with the addon.
