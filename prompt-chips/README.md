# Prompt Chips (Zeron Plugin)

Fast, reversible per-prompt intent toggles, `/slash` expanders, in-app chip editor, and one-click Prompt Stash directly in Zeron's composer.

## Features

- **Toggleable intent pills:** Click a chip to insert its constraint; active chips light up with a check mark—click again to cleanly strip it back out of your draft.
- **Built-in per-prompt overrides:**
  - `Audit only` (`/audit`) — read-only diagnosis & options; no edits yet
  - `Keep chrome` (`/keep`) — preserve existing UI chrome, design-system primitives & registries
  - `Don't land` (`/noland`) — commit on a branch and stop for review
  - `No gates` (`/nogate`) — small low-risk edit; skip heavy gates & tracker boilerplate
  - `Verify live` (`/browser`) — verify live in browser with a screenshot before finishing
  - `Short` (`/short`) — concise, copy-ready 2–3 sentence reply
- **In-app chip manager (`+` button):** Add custom `/trigger` chips, hide any built-in chips you don't want, or reset to defaults—zero config-string syntax required.
- **Prompt Stash (`Cmd+Shift+B` / `Ctrl+Shift+B` or Stash pill):** Set a half-written draft (text + attachments) aside and restore or swap it into any other chat in one click.
- **Pure sandbox:** `ui.add`, `draft`, and `compose` only.
