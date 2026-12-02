--!strict
-- Secure Paste — native Zeron plugin
-- Keeps API keys, tokens, and private keys out of chat transcripts:
-- 1. Masked Secure Paste modal (Ctrl+Shift+V / Cmd+Shift+V or titlebar shield button)
-- 2. Live composer draft secret detector with 1-click "Vault & replace" (or optional auto-vault)
-- 3. Active vaulted secret manager (re-insert reference or shred immediately)

local zeron = require("./zeron")("secure-paste")
local Badge = require("@ds/badge").Badge
local Banner = require("@ds/banner").Banner
local Button = require("@ds/button")
local Dialog = require("@ds/dialog").Dialog
local FadeText = require("@ds/fade_text")
local IconButton = require("@ds/icon_button").IconButton
local TextField = require("@ds/text_field")

type VaultEntry = {
	id: string,
	label: string,
	hint: string,
	path: string,
	created_at: number,
	expires_at: number,
	ttl_hours: number,
}

type SecretMatch = {
	start_pos: number,
	end_pos: number,
	kind: string,
	label: string,
	value: string,
}

type AgentSecretRequest = {
	req_id: string,
	label: string,
	reason: string,
	ttl_hours: number,
	chat: string?,
}

-- Settings
local auto_vault_setting = zeron.setting("auto_vault")
local ttl_hours_setting = zeron.setting("ttl_hours")
local include_hint_setting = zeron.setting("include_env_hint")
local shortcut_setting = zeron.setting("shortcut")

-- Reactive UI state
local modal_open = ui.state("secure_paste.modal_open", false)
local label_input = ui.state("secure_paste.label", "")
local secret_input = ui.state("secure_paste.secret", "")
local saving = ui.state("secure_paste.saving", false)
local vaulting_draft = ui.state("secure_paste.vaulting_draft", false)
local secrets_state = ui.state("secure_paste.secrets", {} :: { VaultEntry })
local active_request = ui.state("secure_paste.active_request", nil :: AgentSecretRequest?)
local ignored_fingerprint = ui.state("secure_paste.ignored_fp", "")
local auto_attempted_fp = ""

local svc = zeron.service()

-- ── Helpers ──────────────────────────────────────────────────────────

local function get_ttl_hours(): number
	local v = ttl_hours_setting:peek()
	if type(v) == "number" then
		return math.clamp(math.floor(v), 1, 168)
	end
	return 24
end

local function format_reference(entry: VaultEntry): string
	if include_hint_setting:peek() ~= false then
		return `[secret: {entry.label} file={entry.path} (chmod 0600, {entry.ttl_hours}h TTL — read directly in shell/code, never echo into chat)]`
	end
	return entry.path
end

local function format_remaining(expires_at: number): string
	local left = expires_at - os.time()
	if left <= 0 then
		return "expiring"
	end
	if left < 3600 then
		return `{math.max(1, math.floor(left / 60))}m left`
	end
	local hrs = math.floor(left / 3600)
	if hrs < 48 then
		return `{hrs}h left`
	end
	return `{math.floor(hrs / 24)}d left`
end

local function apply_secrets(list: any)
	if type(list) == "table" then
		secrets_state:set(list :: { VaultEntry })
	end
end

local function adopt_request(req: any)
	if type(req) == "table" and type(req.req_id) == "string" and req.req_id ~= "" then
		active_request:set({
			req_id = req.req_id,
			label = if type(req.label) == "string" and req.label ~= "" then req.label else "SECRET",
			reason = if type(req.reason) == "string" then req.reason else "",
			ttl_hours = if type(req.ttl_hours) == "number" then req.ttl_hours else get_ttl_hours(),
			chat = if type(req.chat) == "string" then req.chat else nil,
		})
		label_input:set(if type(req.label) == "string" then req.label else "")
		secret_input:set("")
		modal_open:set(true)
	end
end

local function refresh_secrets()
	svc:call("list"):after(function(res: any)
		if type(res) == "table" and type(res.secrets) == "table" then
			apply_secrets(res.secrets)
		end
	end, function(_err: any)
		-- Service may be waiting on first approval; stay quiet during background refresh.
	end)
	svc:call("pending_requests"):after(function(res: any)
		if type(res) == "table" and type(res.requests) == "table" and #res.requests > 0 and active_request:peek() == nil then
			adopt_request(res.requests[1])
		end
	end, function(_err: any)
	end)
end

svc:on("changed", function(data: any)
	if type(data) == "table" and type(data.secrets) == "table" then
		apply_secrets(data.secrets)
	end
end)

svc:on("request_secret", function(data: any)
	adopt_request(data)
end)

-- If the user closes the modal while an agent is awaiting a secret, cancel it cleanly.
ui.effect(function()
	local is_open = modal_open:get()
	if not is_open then
		local req = active_request:peek()
		if req and not saving:peek() then
			active_request:set(nil)
			svc:call("resolve_request", { req_id = req.req_id, cancelled = true })
		end
	end
end)

-- ── Secret Detection ─────────────────────────────────────────────────

local function is_placeholder(v: string): boolean
	local lower = string.lower(v)
	if string.find(lower, "zeron%-secure%-paste", 1, false) then
		return true
	end
	if string.find(lower, "your_", 1, true) or string.find(lower, "replace_me", 1, true)
		or string.find(lower, "example", 1, true) or string.find(lower, "placeholder", 1, true)
		or string.find(lower, "changeme", 1, true) or string.find(lower, "redacted", 1, true) then
		return true
	end
	if string.sub(v, 1, 1) == "$" or string.sub(v, 1, 1) == "<" or string.sub(v, 1, 1) == "/" or string.sub(v, 1, 2) == "~/" then
		return true
	end
	if string.find(v, "••••", 1, true) or string.find(v, "...", 1, true) or string.find(v, "xxxx", 1, true) then
		return true
	end
	return false
end

local function is_boundary_char(ch: string?): boolean
	if not ch or ch == "" then
		return true
	end
	return string.match(ch, "[A-Za-z0-9_%-]") == nil
end

type TokenRule = {
	prefix: string,
	body_pat: string,
	min_len: number,
	kind: string,
	label: string,
}

local TOKEN_RULES: { TokenRule } = {
	{ prefix = "sk-ant-", body_pat = "[A-Za-z0-9_%-]+", min_len = 28, kind = "Anthropic API key", label = "ANTHROPIC_API_KEY" },
	{ prefix = "sk-proj-", body_pat = "[A-Za-z0-9_%-]+", min_len = 28, kind = "OpenAI API key", label = "OPENAI_API_KEY" },
	{ prefix = "sk-or-v1-", body_pat = "[A-Za-z0-9]+", min_len = 32, kind = "OpenRouter API key", label = "OPENROUTER_API_KEY" },
	{ prefix = "sk_live_", body_pat = "[A-Za-z0-9]+", min_len = 24, kind = "Stripe live key", label = "STRIPE_SECRET_KEY" },
	{ prefix = "sk_test_", body_pat = "[A-Za-z0-9]+", min_len = 24, kind = "Stripe test key", label = "STRIPE_TEST_KEY" },
	{ prefix = "rk_live_", body_pat = "[A-Za-z0-9]+", min_len = 24, kind = "Stripe restricted key", label = "STRIPE_RESTRICTED_KEY" },
	{ prefix = "whsec_", body_pat = "[A-Za-z0-9]+", min_len = 24, kind = "Stripe webhook secret", label = "STRIPE_WEBHOOK_SECRET" },
	{ prefix = "github_pat_", body_pat = "[A-Za-z0-9_]+", min_len = 32, kind = "GitHub PAT", label = "GITHUB_TOKEN" },
	{ prefix = "ghp_", body_pat = "[A-Za-z0-9]+", min_len = 28, kind = "GitHub token", label = "GITHUB_TOKEN" },
	{ prefix = "gho_", body_pat = "[A-Za-z0-9]+", min_len = 28, kind = "GitHub OAuth token", label = "GITHUB_TOKEN" },
	{ prefix = "ghu_", body_pat = "[A-Za-z0-9]+", min_len = 28, kind = "GitHub token", label = "GITHUB_TOKEN" },
	{ prefix = "ghs_", body_pat = "[A-Za-z0-9]+", min_len = 28, kind = "GitHub server token", label = "GITHUB_TOKEN" },
	{ prefix = "ghr_", body_pat = "[A-Za-z0-9]+", min_len = 28, kind = "GitHub refresh token", label = "GITHUB_TOKEN" },
	{ prefix = "tml-", body_pat = "[A-Za-z0-9_%-]+", min_len = 28, kind = "Tinker API key", label = "TINKER_API_KEY" },
	{ prefix = "lens_", body_pat = "[A-Za-z0-9]+", min_len = 28, kind = "Sirv Lens token", label = "LENS_API_TOKEN" },
	{ prefix = "xoxb-", body_pat = "[A-Za-z0-9%-]+", min_len = 24, kind = "Slack bot token", label = "SLACK_BOT_TOKEN" },
	{ prefix = "xoxp-", body_pat = "[A-Za-z0-9%-]+", min_len = 24, kind = "Slack user token", label = "SLACK_USER_TOKEN" },
	{ prefix = "xapp-", body_pat = "[A-Za-z0-9%-]+", min_len = 24, kind = "Slack app token", label = "SLACK_APP_TOKEN" },
	{ prefix = "AIza", body_pat = "[A-Za-z0-9_%-]+", min_len = 35, kind = "Google API key", label = "GOOGLE_API_KEY" },
	{ prefix = "hf_", body_pat = "[A-Za-z0-9]+", min_len = 28, kind = "HuggingFace token", label = "HF_TOKEN" },
	{ prefix = "lin_api_", body_pat = "[A-Za-z0-9]+", min_len = 28, kind = "Linear API key", label = "LINEAR_API_KEY" },
	{ prefix = "npm_", body_pat = "[A-Za-z0-9]+", min_len = 28, kind = "npm token", label = "NPM_TOKEN" },
	{ prefix = "re_", body_pat = "[A-Za-z0-9_]+", min_len = 24, kind = "Resend API key", label = "RESEND_API_KEY" },
	{ prefix = "sbp_", body_pat = "[A-Za-z0-9]+", min_len = 28, kind = "Supabase token", label = "SUPABASE_ACCESS_TOKEN" },
	{ prefix = "sk-", body_pat = "[A-Za-z0-9]+", min_len = 38, kind = "API secret key", label = "API_SECRET_KEY" },
}

local function guess_label(val: string): string
	local trimmed = string.gsub(string.gsub(val, "^%s+", ""), "%s+$", "")
	if string.find(trimmed, "-----BEGIN ", 1, true) then
		return "PRIVATE_KEY"
	end
	for _, rule in TOKEN_RULES do
		if string.sub(trimmed, 1, #rule.prefix) == rule.prefix then
			return rule.label
		end
	end
	if string.match(trimmed, "^AKIA[0-9A-Z]+$") and #trimmed == 20 then
		return "AWS_ACCESS_KEY_ID"
	end
	if string.match(trimmed, "^eyJ[A-Za-z0-9_%-]+%.eyJ[A-Za-z0-9_%-]+") then
		return "JWT_TOKEN"
	end
	return "SECRET"
end

local function detect_secrets(text: string): { SecretMatch }
	if text == "" or #text < 16 then
		return {}
	end
	local raw: { SecretMatch } = {}

	-- 1. PEM private keys
	do
		local pos = 1
		while true do
			local s, e = string.find(text, "%-%-%-%-%-BEGIN [A-Z0-9 ]*PRIVATE KEY%-%-%-%-%-.-%-%-%-%-%-END [A-Z0-9 ]*PRIVATE KEY%-%-%-%-%-", pos)
			if not s or not e then
				break
			end
			table.insert(raw, {
				start_pos = s,
				end_pos = e,
				kind = "Private key",
				label = "PRIVATE_KEY",
				value = string.sub(text, s, e),
			})
			pos = e + 1
		end
	end

	-- 2. Prefixed provider tokens
	for _, rule in TOKEN_RULES do
		local pos = 1
		while true do
			local s = string.find(text, rule.prefix, pos, true)
			if not s then
				break
			end
			local prev_ch = if s > 1 then string.sub(text, s - 1, s - 1) else ""
			if is_boundary_char(prev_ch) then
				local body_start = s + #rule.prefix
				local bs, be = string.find(text, "^" .. rule.body_pat, body_start)
				if bs and be then
					local full = string.sub(text, s, be)
					if #full >= rule.min_len and not is_placeholder(full) then
						table.insert(raw, {
							start_pos = s,
							end_pos = be,
							kind = rule.kind,
							label = rule.label,
							value = full,
						})
					end
					pos = be + 1
				else
					pos = s + #rule.prefix
				end
			else
				pos = s + 1
			end
		end
	end

	-- 3. AWS Access Key IDs (AKIA + 16 uppercase alnum)
	do
		local pos = 1
		while true do
			local s = string.find(text, "AKIA", pos, true)
			if not s then
				break
			end
			local prev_ch = if s > 1 then string.sub(text, s - 1, s - 1) else ""
			local cand = string.sub(text, s, s + 19)
			local next_ch = string.sub(text, s + 20, s + 20)
			if is_boundary_char(prev_ch) and is_boundary_char(next_ch) and #cand == 20 and string.match(cand, "^AKIA[0-9A-Z]+$") then
				table.insert(raw, {
					start_pos = s,
					end_pos = s + 19,
					kind = "AWS access key",
					label = "AWS_ACCESS_KEY_ID",
					value = cand,
				})
				pos = s + 20
			else
				pos = s + 4
			end
		end
	end

	-- 4. JWTs (eyJ...eyJ...sig)
	do
		local pos = 1
		while true do
			local s, e = string.find(text, "eyJ[A-Za-z0-9_%-]+%.eyJ[A-Za-z0-9_%-]+%.[A-Za-z0-9_%-]+", pos)
			if not s or not e then
				break
			end
			local full = string.sub(text, s, e)
			if #full >= 40 and not is_placeholder(full) then
				table.insert(raw, {
					start_pos = s,
					end_pos = e,
					kind = "JWT token",
					label = "JWT_TOKEN",
					value = full,
				})
			end
			pos = e + 1
		end
	end

	-- 5. Bearer tokens (`Bearer <long-token>`)
	do
		local pos = 1
		while true do
			local s, e, tok = string.find(text, "[Bb]earer%s+([A-Za-z0-9_%-%.~+/=]+)", pos)
			if not s or not e or not tok then
				break
			end
			local tok_start = e - #tok + 1
			if #tok >= 24 and not is_placeholder(tok) then
				table.insert(raw, {
					start_pos = tok_start,
					end_pos = e,
					kind = "Bearer token",
					label = "BEARER_TOKEN",
					value = tok,
				})
			end
			pos = e + 1
		end
	end

	-- 6. Explicit KEY=VALUE env assignments for sensitive var names
	do
		local pos = 1
		while true do
			local s, e, var_name, eq_val = string.find(text, "([A-Z][A-Z0-9_]+)%s*=%s*[\"']?([^%s\"'`]+)[\"']?", pos)
			if not s or not e or not var_name or not eq_val then
				break
			end
			local sensitive = string.find(var_name, "API_KEY", 1, true)
				or string.find(var_name, "SECRET", 1, true)
				or string.find(var_name, "TOKEN", 1, true)
				or string.find(var_name, "PASSWORD", 1, true)
				or string.find(var_name, "PRIVATE_KEY", 1, true)
				or string.find(var_name, "ACCESS_KEY", 1, true)
			if sensitive and #eq_val >= 16 and not is_placeholder(eq_val) then
				local val_s = string.find(text, eq_val, s + #var_name, true)
				if val_s then
					table.insert(raw, {
						start_pos = val_s,
						end_pos = val_s + #eq_val - 1,
						kind = var_name,
						label = var_name,
						value = eq_val,
					})
				end
			end
			pos = e + 1
		end
	end

	-- Deduplicate overlapping spans (prefer earlier start, then longer span)
	table.sort(raw, function(a: SecretMatch, b: SecretMatch): boolean
		if a.start_pos ~= b.start_pos then
			return a.start_pos < b.start_pos
		end
		return (a.end_pos - a.start_pos) > (b.end_pos - b.start_pos)
	end)

	local merged: { SecretMatch } = {}
	for _, m in raw do
		local prev = merged[#merged]
		if not prev or m.start_pos > prev.end_pos then
			table.insert(merged, m)
		end
	end
	return merged
end

local function matches_fingerprint(matches: { SecretMatch }): string
	if #matches == 0 then
		return ""
	end
	local parts: { string } = {}
	for _, m in matches do
		-- Fingerprint by span positions + length + kind (never store full raw secret)
		table.insert(parts, `{m.start_pos}:{m.end_pos}:{m.kind}:{#m.value}`)
	end
	return table.concat(parts, "|")
end

local function summarize_kinds(matches: { SecretMatch }): string
	local seen: { [string]: boolean } = {}
	local out: { string } = {}
	for _, m in matches do
		if not seen[m.kind] then
			seen[m.kind] = true
			table.insert(out, m.kind)
		end
	end
	return table.concat(out, ", ")
end

-- ── Vault Actions ────────────────────────────────────────────────────

local function open_modal()
	modal_open:set(true)
	refresh_secrets()
end

local function submit_modal()
	if saving:peek() then
		return
	end
	local raw_val = secret_input:peek()
	if raw_val == "" or string.match(raw_val, "^%s*$") then
		return
	end
	local req = active_request:peek()
	local raw_label = string.gsub(string.gsub(label_input:peek(), "^%s+", ""), "%s+$", "")
	local final_label = if raw_label ~= "" then raw_label elseif req then req.label else guess_label(raw_val)
	local ttl = if req then req.ttl_hours else get_ttl_hours()
	saving:set(true)
	svc:call("store", { label = final_label, value = raw_val, ttl_hours = ttl }):after(function(res: any)
		saving:set(false)
		secret_input:set("")
		label_input:set("")
		if req then
			active_request:set(nil)
		end
		modal_open:set(false)
		if type(res) == "table" then
			apply_secrets(res.secrets)
			local entry = res.entry :: VaultEntry?
			if entry then
				if req then
					svc:call("resolve_request", { req_id = req.req_id, entry = entry })
				else
					local d = zeron.draft()
					local sid = if d then d.session else nil
					zeron.compose(format_reference(entry), { session = sid })
				end
				zeron.toast(zeron.s("toast.vaulted", { label = entry.label, hours = entry.ttl_hours }))
			end
		end
	end, function(err: any)
		saving:set(false)
		zeron.toast(zeron.s("toast.error", { err = tostring(err) }))
	end)
end

local function vault_current_draft()
	if vaulting_draft:peek() then
		return
	end
	local d = zeron.draft()
	if not d or type(d.text) ~= "string" or d.text == "" then
		return
	end
	local original = d.text
	local target_session = d.session
	local matches = detect_secrets(original)
	if #matches == 0 then
		return
	end

	vaulting_draft:set(true)
	local ttl = get_ttl_hours()
	local replacements: { [number]: string } = {}
	local total = #matches
	local done = 0
	local failed: string? = nil
	local last_entry: VaultEntry? = nil

	local function finish_one()
		done += 1
		if done < total then
			return
		end
		vaulting_draft:set(false)
		if failed then
			zeron.toast(zeron.s("toast.error", { err = failed }))
			return
		end
		-- Rebuild text from end to start so span indices remain exact
		local updated = original
		for i = total, 1, -1 do
			local m = matches[i]
			local rep = replacements[i]
			if rep then
				updated = string.sub(updated, 1, m.start_pos - 1) .. rep .. string.sub(updated, m.end_pos + 1)
			end
		end
		ignored_fingerprint:set("")
		auto_attempted_fp = ""
		zeron.compose(updated, { replace = true, session = target_session })
		if total == 1 and last_entry then
			zeron.toast(zeron.s("toast.vaulted", { label = last_entry.label, hours = last_entry.ttl_hours }))
		else
			zeron.toast(zeron.s("toast.vaulted_many", { n = total, hours = ttl }))
		end
	end

	for i, m in matches do
		svc:call("store", { label = m.label, value = m.value, ttl_hours = ttl }):after(function(res: any)
			if type(res) == "table" then
				apply_secrets(res.secrets)
				local entry = res.entry :: VaultEntry?
				if entry then
					last_entry = entry
					replacements[i] = format_reference(entry)
				end
			end
			finish_one()
		end, function(err: any)
			failed = failed or tostring(err)
			finish_one()
		end)
	end
end

local function shred_one(entry: VaultEntry)
	svc:call("shred", { id = entry.id }):after(function(res: any)
		if type(res) == "table" then
			apply_secrets(res.secrets)
		end
		zeron.toast(zeron.s("toast.shredded", { label = entry.label }))
	end, function(err: any)
		zeron.toast(zeron.s("toast.error", { err = tostring(err) }))
	end)
end

local function shred_all()
	svc:call("shred_all"):after(function(res: any)
		apply_secrets({})
		local n = if type(res) == "table" and type(res.count) == "number" then res.count else 0
		zeron.toast(zeron.s("toast.shredded_all", { n = n }))
	end, function(err: any)
		zeron.toast(zeron.s("toast.error", { err = tostring(err) }))
	end)
end

-- ── Keyboard Commands ────────────────────────────────────────────────

ui.command {
	id = "open",
	title = zeron.s("command.open"),
	menu = "Edit",
	key = function(): string
		local k = shortcut_setting:get()
		return if type(k) == "string" then k else "cmd+shift+v"
	end,
	run = open_modal,
}

ui.command {
	id = "vault_draft",
	title = zeron.s("command.redact"),
	menu = "Edit",
	run = vault_current_draft,
}

-- Auto-vault watcher (only runs when user enables auto_vault setting)
ui.effect(function()
	local d = zeron.draft()
	local auto_on = auto_vault_setting:get() == true
	if not d or type(d.text) ~= "string" or d.text == "" then
		if ignored_fingerprint:peek() ~= "" then
			ignored_fingerprint:set("")
		end
		auto_attempted_fp = ""
		return
	end
	if not auto_on or vaulting_draft:peek() then
		return
	end
	local matches = detect_secrets(d.text)
	if #matches == 0 then
		return
	end
	local fp = matches_fingerprint(matches)
	if fp == auto_attempted_fp or fp == ignored_fingerprint:peek() then
		return
	end
	auto_attempted_fp = fp
	vault_current_draft()
end)

-- ── UI: Titlebar Shield Button + Secure Paste Dialog ─────────────────

local function VaultRow(entry: VaultEntry): Node
	return ui.row {
		w_full = true,
		items = "center",
		gap = "$space.2",
		px = "$space.3",
		py = "$space.2",
		rounded = "$radius.md",
		bg = "$surface.sunken",
		border = 1,
		border_color = "$border.subtle",
		ui.column {
			grow = 1,
			min_w = 0,
			gap = "$zeron.space.hair",
			ui.row {
				items = "center",
				gap = "$space.2",
				FadeText {
					entry.label,
					text_size = "$font.size.sm",
					weight = "$font.weight.medium",
					color = "$text.primary",
				},
				Badge {
					format_remaining(entry.expires_at),
					tone = "neutral",
					size = "sm",
				},
			},
			ui.text {
				entry.hint,
				font = "$font.mono",
				text_size = "$font.size.xs",
				color = "$text.tertiary",
			},
		},
		Button {
			zeron.t("dialog.insert"),
			size = "xs",
			tone = "secondary",
			on_click = function()
				local d = zeron.draft()
				local sid = if d then d.session else nil
				zeron.compose(format_reference(entry), { session = sid })
				modal_open:set(false)
			end,
		},
		IconButton {
			icon = "trash-bin-minimalistic",
			label = zeron.t("dialog.shred"),
			size = "sm",
			tone = "danger",
			on_click = function()
				shred_one(entry)
			end,
		},
	}
end

zeron.place {
	at = "#titlebar-actions",
	before = function(): Node
		refresh_secrets()
		return ui.row {
			items = "center",
			gap = "$space.1",
			IconButton {
				icon = "shield-check",
				label = zeron.t("tooltip"),
				size = "md",
				tone = "bar",
				tooltip_side = "bottom",
				lit = modal_open,
				on_click = open_modal,
			},
			ui.show(function(): boolean
				return #secrets_state:get() > 0
			end, ui.button {
				px = "$space.1",
				h = 18,
				min_w = 18,
				rounded = "$radius.full",
				bg = "$zeron.secondary.bg",
				color = "$text.secondary",
				cursor = "pointer",
				items = "center",
				justify = "center",
				on_click = open_modal,
				ui.text {
					function(): string
						return tostring(#secrets_state:get())
					end,
					text_size = "$font.size.xs",
					weight = "$font.weight.medium",
					tabular = true,
				},
			}),
			Dialog {
				open = modal_open,
				size = "md",
				icon = "shield-check",
				title = zeron.t("dialog.title"),
				body = zeron.t("dialog.body"),
				dismissable = true,
				hold = function(): boolean
					return saving:get()
				end,
				confirm = {
					label = function(): string
						if active_request:get() ~= nil then
							return zeron.s("dialog.confirm_request")
						end
						return zeron.s("dialog.confirm")
					end,
					keep_open = true,
					busy = function(): boolean
						return saving:get()
					end,
					disabled = function(): boolean
						local v = secret_input:get()
						return v == "" or string.match(v, "^%s*$") ~= nil
					end,
					on_click = submit_modal,
				},
				cancel = zeron.t("dialog.cancel"),
				build = function(): Node
					return ui.column {
						w_full = true,
						gap = "$space.3",
						ui.show(function(): boolean
							return active_request:get() ~= nil
						end, ui.column {
							w_full = true,
							gap = "$space.1",
							px = "$space.3",
							py = "$space.2",
							rounded = "$radius.md",
							bg = "$zeron.tone.info.wash",
							border = 1,
							border_color = "$zeron.tone.info.edge",
							ui.row {
								items = "center",
								gap = "$space.2",
								Badge { zeron.t("dialog.request_badge"), tone = "info", size = "sm" },
								ui.text {
									function(): string
										local r = active_request:get()
										return if r then r.label else ""
									end,
									font = "$font.mono",
									text_size = "$font.size.xs",
									weight = "$font.weight.medium",
									color = "$text.primary",
								},
							},
							ui.show(function(): boolean
								local r = active_request:get()
								return r ~= nil and r.reason ~= ""
							end, ui.text {
								function(): string
									local r = active_request:get()
									return if r then r.reason else ""
								end,
								text_size = "$font.size.sm",
								color = "$text.secondary",
								wrap = true,
							}),
						}),
						TextField {
							value = secret_input,
							label = zeron.t("dialog.secret_field"),
							placeholder = zeron.t("dialog.secret_placeholder"),
							password = true,
							clearable = true,
							autofocus = true,
							w_full = true,
							on_commit = function()
								submit_modal()
							end,
						},
						TextField {
							value = label_input,
							label = zeron.t("dialog.label_field"),
							placeholder = zeron.t("dialog.label_placeholder"),
							clearable = true,
							w_full = true,
							on_commit = function()
								submit_modal()
							end,
						},
						ui.show(function(): boolean
							return #secrets_state:get() > 0
						end, ui.column {
							w_full = true,
							gap = "$space.2",
							pt = "$space.2",
							border_sides = { 1, 0, 0, 0 },
							border_color = "$border.subtle",
							ui.row {
								w_full = true,
								items = "center",
								justify = "between",
								ui.text {
									zeron.t("dialog.active_heading"),
									text_size = "$font.size.xs",
									weight = "$font.weight.medium",
									color = "$text.secondary",
								},
								Button {
									zeron.t("dialog.shred_all"),
									size = "xs",
									tone = "ghost",
									on_click = shred_all,
								},
							},
							ui.scroll {
								w_full = true,
								max_h = 180,
								ui.column {
									w_full = true,
									gap = "$space.1",
									ui.each(
										secrets_state,
										VaultRow,
										{
											key = function(entry: VaultEntry): string
												return entry.id
											end,
										}
									),
								},
							},
						}),
					}
				end,
			},
		}
	end,
}

-- ── UI: Live Composer Secret Warning Banner ──────────────────────────

zeron.place {
	at = "#composer-toolbar",
	before = function(): Node
		local detected = ui.computed(function(): { SecretMatch }
			local d = zeron.draft()
			if not d or type(d.text) ~= "string" or d.text == "" then
				return {}
			end
			return detect_secrets(d.text)
		end)

		local should_show = ui.computed(function(): boolean
			local m = detected:get()
			if #m == 0 then
				return false
			end
			local fp = matches_fingerprint(m)
			return fp ~= ignored_fingerprint:get()
		end)

		return ui.show(function(): boolean
			return should_show:get()
		end, ui.div {
			w_full = true,
			mt = "$space.2",
			Banner {
				tone = "warning",
				icon = "shield-check",
				title = function(): string
					local m = detected:get()
					return zeron.s("banner.detected", { n = #m })
				end,
				body = function(): string
					return summarize_kinds(detected:get())
				end,
				actions = {
					{
						label = zeron.t("banner.vault_action"),
						primary = true,
						on_click = vault_current_draft,
					},
					{
						label = zeron.t("banner.ignore_action"),
						on_click = function()
							ignored_fingerprint:set(matches_fingerprint(detected:peek()))
						end,
					},
				},
			},
		})
	end,
}
