# Prompt Chips (Zeron Plugin)

Stop retyping the same constraints in every chat. **Prompt Chips** adds compact one-click constraint pills and `/slash` expanders right inside Zeron's composer.

## Built-in chips & slash triggers

| Trigger | Chip | Expansion |
|---|---|---|
| `/dream` | Dream Team | Split frontend/UI to Opus 5.5 and backend/architecture to Gemini 4 Neon; avoid Codex. |
| `/coord` | Coordinator | Coordinate landings through the active coordinator; never run parallel gates/typecheck outside the shared heavy queue. |
| `/keep` | Keep Chrome | Preserve existing app chrome, design-system primitives, and unified registries; no invented Tailwind or off-palette colors. |
| `/audit` | Audit Only | Read-only investigation and findings only — do not edit files until authorized. |
| `/tdd` | Strict TDD | Use red-green TDD through public interfaces; mock only paid external APIs. |
| `/short` | Short Reply | Keep the reply concise and copy-ready (2–3 sentences max). |

## Custom chips

Add your own in **Settings → Plugins → Prompt Chips → Custom chips**:

```text
/pr=PR Summary::Write a crisp PR summary with user-visible changes and risks; /sql=EXPLAIN::Include EXPLAIN ANALYZE before changing any query.
```

## Permissions

Only `ui.add`, `draft`, and `compose` — 100% sandboxed, zero shell commands or network access.
