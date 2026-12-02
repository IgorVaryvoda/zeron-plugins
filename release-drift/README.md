# Release Drift (Zeron Plugin)

See at a glance whether production is caught up with `staging` and `dev`, directly in Zeron's title bar.

## How it works

1. Fetches your configured public JSON release manifest (any endpoint returning `buildId`, `sha`, `commit`, or `gitSha` + optional `productVersionLabel`/`version`).
2. Auto-detects the Zeron project checkout containing that deployed commit (or uses your configured repo folder) and compares it against `origin/main`, `origin/staging`, and `origin/dev` via read-only `git rev-list` and `git log`.
3. Shows a live compact pill in `#titlebar-actions` (e.g. `prod: up to date` or `prod: -12 stg · -18 dev`) and opens a dialog (`Ctrl+Shift+D` / `Cmd+Shift+D`) with the deployed SHA, branch deltas, and latest unshipped commits.
