# Usage Guard (Zeron Plugin)

Never get surprised by a rate limit, weekly quota reset, or silently expired provider login again.

## Features

- **Title bar HUD:** Shows the lowest remaining quota across active providers and exact time until reset (e.g. `quota: 74% · 2h 15m`), color-coded by headroom.
- **Full provider & window breakdown (`Ctrl+Shift+U` / `Cmd+Shift+U`):** Every provider's active and saved accounts, per-window usage bars, exact reset countdowns, and one-click `when_idle` account switching. Emails use Zeron's `@ds/private_text` blur.
- **Headless auth & limit alerts (`service.luau`):** Instant desktop notification on `login.expired`, `account.signed_out`, `limit.hit`, and low-quota threshold crossings—even while the window is closed.
- **Optional auto-rotation:** Enable **Auto-rotate saved accounts on low quota** in Settings to switch cleanly (`when_idle = true`) to the saved account with the highest remaining quota.

## Permissions

Native Zeron agent APIs only (`ui.add`, `usage.read`, `accounts.read`, `accounts.switch`, `notifications`, `service`) — zero shell commands, zero external network requests.
