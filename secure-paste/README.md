# Secure Paste (Zeron Plugin)

Keep API keys, bearer tokens, JWTs, and private keys out of LLM prompts, provider logs, cloud sync, and local `.jsonl` transcripts.

## How it works

1. **Masked Secure Paste modal (`Ctrl+Shift+V` / `Cmd+Shift+V` or the shield button in the title bar):**
   - Paste a secret into a masked password field (optional label/env var name).
   - Written atomically via `stdin` (never passed in CLI args) to `~/.cache/zeron-secure-paste/<id>.secret` with `0700` directory and `0600` file permissions.
   - Inserts a clean file reference into the active chat composer so agents can read it directly in shell/code without the raw secret ever touching chat history.
   - Active secrets can be re-inserted or shredded immediately from the modal.

2. **Live composer secret detector:**
   - Watches the composer draft for common secret shapes (OpenAI, Anthropic, Stripe, GitHub, Tinker, Sirv Lens, AWS, Google, Slack, JWTs, Bearer tokens, PEM private keys, and `*_API_KEY=` / `*_TOKEN=` / `*_SECRET=` assignments).
   - Shows a one-click **Vault & replace** warning bar right above the composer toolbar—or automatically vaults and replaces them if **Auto-vault detected secrets** is enabled in Settings → Plugins → Secure Paste.

3. **Automatic TTL expiry:**
   - Background service sweeps and deletes expired secret files every 10 minutes (default lifetime: 24 hours, configurable from 1 to 168 hours).
