# Zeron Plugins

Signed, native Luau plugins for [Zeron](https://zeron.sh) by [Igor Varyvoda](https://github.com/IgorVaryvoda).

## Plugins

| Plugin | What it does | Permissions |
|---|---|---|
| **[Secure Paste](./secure-paste)** (`v0.2.0`) | Keep API keys, tokens, and private keys out of chat transcripts. Masked `Cmd+Shift+V` / `Ctrl+Shift+V` modal, agent-callable `request_secret` tool, live composer secret detector, and atomic `chmod 0600` ephemeral files with automatic TTL shredding. | `ui.add`, `draft`, `compose`, `service`, `commands` (`python3`), `tools`, `notifications` |
| **[Prompt Chips](./prompt-chips)** (`v0.1.0`) | One-click constraint chips and `/slash` prompt expanders (`/dream`, `/coord`, `/keep`, `/audit`, `/tdd`, `/short`) right above Zeron's composer toolbar, plus custom snippets and short-screenshot intent helpers. | `ui.add`, `draft`, `compose` |
| **[Usage Guard](./usage-guard)** (`v0.1.0`) | Live provider quota & reset-countdown pill in Zeron's title bar, `Cmd+Shift+U` / `Ctrl+Shift+U` breakdown & saved-account switcher, headless `limit.hit` / `login.expired` notifications, and optional `when_idle` auto-rotation. | `ui.add`, `usage.read`, `accounts.read`, `accounts.switch`, `notifications`, `service` |
| **[Release Drift](./release-drift)** (`v0.1.0`) | Live production release-manifest vs. `origin/main`, `origin/staging`, and `origin/dev` commit drift pill in Zeron's title bar (`Cmd+Shift+D` / `Ctrl+Shift+D`), showing deployed SHA and latest unshipped commits. | `ui.add`, `network`, `service`, `commands` (`git`), `sessions.read`, `links.open` |
| **[Sirvant Control Room](./sirvant-control)** (`v0.1.0`) | Native Sirvant sidebar page + titlebar attention HUD (`Cmd+Shift+S` / `Ctrl+Shift+S`): approve/deny pending Sirvant approvals inline, acknowledge failed runs, inspect invocations, and monitor server-side Sirvant model account health & `sign_in_due` alerts. | `ui.add`, `network` (`work.sirv.studio`), `pages.add`, `navigate`, `links.open`, `notifications` |
| **[Sirvant PR Radar](./sirvant-pr-radar)** (`v0.1.0`) | Live open PRs, CI check verdicts, Sirvant review decisions, and VibeQ task-linkage HUD in Zeron's title bar (`Cmd+Shift+G` / `Ctrl+Shift+G`) with failure notifications. | `ui.add`, `network` (`work.sirv.studio`), `links.open`, `notifications` |

## Installing in Zeron

### Option 1 — Signed `.zeron-plugin` file (fastest)

Download any `.zeron-plugin` bundle from [Releases](https://github.com/IgorVaryvoda/zeron-plugins/releases/latest) and open **Zeron → Settings → Plugins → Install…** (or paste the asset URL directly).

### Option 2 — Install straight from a GitHub folder

In **Zeron → Settings → Plugins → Install…**, paste any plugin's folder link:

- `https://github.com/IgorVaryvoda/zeron-plugins/tree/main/secure-paste`
- `https://github.com/IgorVaryvoda/zeron-plugins/tree/main/prompt-chips`
- `https://github.com/IgorVaryvoda/zeron-plugins/tree/main/usage-guard`
- `https://github.com/IgorVaryvoda/zeron-plugins/tree/main/release-drift`
- `https://github.com/IgorVaryvoda/zeron-plugins/tree/main/sirvant-control`
- `https://github.com/IgorVaryvoda/zeron-plugins/tree/main/sirvant-pr-radar`

Every plugin folder is signed with Ed25519 in its `zeron-plugin.json` and verified by Zeron before install.

## License

MIT — see [LICENSE](./LICENSE).
