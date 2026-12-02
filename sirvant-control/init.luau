--!strict
-- Sirvant Control Room — native Zeron sidebar page + titlebar attention pill
-- + inline approve/deny/acknowledge actions + server-side Sirvant model pool monitor.

local zeron = require("./zeron")("sirvant-control")
local Badge = require("@ds/badge").Badge
local Button = require("@ds/button")
local Dialog = require("@ds/dialog").Dialog
local EmptyState = require("@ds/empty_state")
local FadeText = require("@ds/fade_text")
local ProgressBar = require("@ds/progress").ProgressBar
local Tabs = require("@ds/tabs")

local BASE_URL = "https://work.sirv.studio"

type ApprovalObj = {
	id: string?,
	requestEventId: string?,
	kind: string?,
	risk: string?,
	action: string?,
	expectedEffect: string?,
}

type AttentionItem = {
	id: string,
	category: string,
	title: string,
	summary: string,
	cause: string?,
	invocationId: string?,
	href: string?,
	createdAt: string?,
	acknowledgment: { generation: string }?,
	approval: ApprovalObj?,
}

type InvocationItem = {
	id: string,
	source: string,
	title: string,
	summary: string,
	status: string,
	ended: boolean,
	taskTitle: string?,
	createdAt: string?,
}

type PoolAccount = {
	id: string,
	label: string,
	provider: string,
	status: string,
	week_used_percent: number?,
	sign_in_due: boolean,
	active: number?,
	max: number?,
	owner_name: string?,
	cooldown_until: string?,
}

local token_setting = zeron.setting("token")
local notify_setting = zeron.setting("notify_attention")
local poll_setting = zeron.setting("poll_seconds")
local shortcut_setting = zeron.setting("shortcut")

local attention_state = ui.state("sirvant.attention", {} :: { AttentionItem })
local attention_count = ui.state("sirvant.attention_count", 0)
local invocations_state = ui.state("sirvant.invocations", {} :: { InvocationItem })
local accounts_state = ui.state("sirvant.accounts", {} :: { PoolAccount })
local admin_pool_state = ui.state("sirvant.admin_pool", {} :: { PoolAccount })
local conn_error = ui.state("sirvant.error", nil :: string?)
local loading_state = ui.state("sirvant.loading", false)
local action_busy = ui.state("sirvant.busy", false)
local modal_open = ui.state("sirvant.modal_open", false)
local active_tab = ui.state("sirvant.tab", "attention")

local seen_attention_ids: { [string]: boolean } = {}
local alerted_signin: { [string]: boolean } = {}
local hydrated_once = false

local function trim(s: string): string
	return (string.gsub(string.gsub(s, "^%s+", ""), "%s+$", ""))
end

local function get_token(): string
	local t = token_setting:peek()
	return if type(t) == "string" then trim(t) else ""
end

local function auth_headers(tok: string): { [string]: string }
	return {
		["Authorization"] = `Bearer {tok}`,
		["Content-Type"] = "application/json",
		["Accept"] = "application/json",
	}
end

local function category_tone(cat: string): "danger" | "warning" | "info" | "neutral"
	if cat == "failed" or cat == "blocked" then
		return "danger"
	elseif cat == "approval" or cat == "evidence_gap" or cat == "stale" then
		return "warning"
	end
	return "info"
end

local function status_tone(st: string): "success" | "danger" | "warning" | "accent" | "neutral"
	local s = string.lower(st)
	if s == "completed" or s == "succeeded" or s == "done" then
		return "success"
	elseif s == "failed" or s == "error" or s == "errored" then
		return "danger"
	elseif s == "waiting_approval" or s == "blocked" or s == "cancelled" or s == "stopped" then
		return "warning"
	elseif s == "running" or s == "leased" or s == "queued" or s == "starting" then
		return "accent"
	end
	return "neutral"
end

local function sign_in_due_count(): number
	local n = 0
	for _, a in accounts_state:get() do
		if a.sign_in_due then
			n += 1
		end
	end
	return n
end

local function fetch_all()
	local tok = get_token()
	if tok == "" then
		conn_error:set("Add your VibeQ MCP token in Settings -> Plugins -> Sirvant Control Room.")
		return
	end
	if loading_state:peek() then
		return
	end
	loading_state:set(true)
	local headers = auth_headers(tok)
	local remaining = 3
	local function done_one()
		remaining -= 1
		if remaining <= 0 then
			loading_state:set(false)
			hydrated_once = true
		end
	end

	-- 1. Attention (approvals, blocked, failed, evidence_gap, stale)
	ui.fetch(`{BASE_URL}/api/sirvant/attention?limit=50`, { method = "GET", headers = headers }):after(function(res: any)
		if res and res.ok and type(res.json) == "table" then
			conn_error:set(nil)
			local raw_items = if type(res.json.items) == "table" then res.json.items else {}
			local parsed: { AttentionItem } = {}
			for _, it in raw_items do
				if type(it) == "table" and type(it.id) == "string" then
					local item: AttentionItem = {
						id = it.id,
						category = tostring(it.category or it.kind or "attention"),
						title = tostring(it.title or "Sirvant item"),
						summary = tostring(it.summary or ""),
						cause = if type(it.cause) == "string" then it.cause else nil,
						invocationId = if type(it.invocationId) == "string" then it.invocationId else nil,
						href = if type(it.href) == "string" then it.href else nil,
						createdAt = if type(it.createdAt) == "string" then it.createdAt else nil,
						acknowledgment = if type(it.acknowledgment) == "table" and type(it.acknowledgment.generation) == "string"
							then { generation = it.acknowledgment.generation }
							else nil,
						approval = if type(it.approval) == "table" then it.approval else nil,
					}
					table.insert(parsed, item)
					if hydrated_once and not seen_attention_ids[item.id] and notify_setting:peek() ~= false then
						pcall(function()
							zeron.notify {
								title = `Sirvant [{item.category}]: {item.title}`,
								body = item.cause or item.summary,
							}
						end)
					end
					seen_attention_ids[item.id] = true
				end
			end
			attention_state:set(parsed)
			attention_count:set(if type(res.json.count) == "number" then res.json.count else #parsed)
		elseif res and res.status == 401 then
			conn_error:set("Token rejected (401). Mint a fresh token at work.sirv.studio/auth/mcp-token.")
		end
		done_one()
	end, function(err: any)
		conn_error:set(tostring(err))
		done_one()
	end)

	-- 2. Recent invocations
	ui.fetch(`{BASE_URL}/api/sirvant/invocations?limit=35`, { method = "GET", headers = headers }):after(function(res: any)
		if res and res.ok and type(res.json) == "table" and type(res.json.invocations) == "table" then
			local list: { InvocationItem } = {}
			for _, inv in res.json.invocations do
				if type(inv) == "table" and type(inv.id) == "string" then
					local req = if type(inv.request) == "table" then inv.request else {}
					local exec = if type(inv.execution) == "table" then inv.execution else {}
					local task_obj = if type(inv.task) == "table" then inv.task else nil
					table.insert(list, {
						id = inv.id,
						source = tostring(inv.source or "sirvant"),
						title = tostring(req.title or "Sirvant run"),
						summary = tostring(req.summary or ""),
						status = tostring(exec.status or "unknown"),
						ended = exec.ended == true,
						taskTitle = if task_obj and type(task_obj.title) == "string" then task_obj.title else nil,
						createdAt = if type(inv.createdAt) == "string" then inv.createdAt else nil,
					})
				end
			end
			invocations_state:set(list)
		end
		done_one()
	end, function(_err: any)
		done_one()
	end)

	-- 3. Sirvant model accounts & admin pool
	ui.fetch(`{BASE_URL}/api/sirvant-accounts`, { method = "GET", headers = headers }):after(function(res: any)
		if res and res.ok and type(res.json) == "table" then
			local mine: { PoolAccount } = {}
			if type(res.json.accounts) == "table" then
				for _, a in res.json.accounts do
					if type(a) == "table" and type(a.id) == "string" then
						local row: PoolAccount = {
							id = a.id,
							label = tostring(a.label or a.id),
							provider = tostring(a.provider or "anthropic"),
							status = tostring(a.status or "active"),
							week_used_percent = if type(a.week_used_percent) == "number" then a.week_used_percent else nil,
							sign_in_due = a.sign_in_due == true,
						}
						table.insert(mine, row)
						if row.sign_in_due and not alerted_signin[row.id] and notify_setting:peek() ~= false then
							alerted_signin[row.id] = true
							pcall(function()
								zeron.notify {
									title = `Sirvant login due: {row.label}`,
									body = `Re-authenticate {row.provider} in VibeQ -> Sirvant Accounts before runs fall back.`,
								}
							end)
						end
					end
				end
			end
			accounts_state:set(mine)

			local pool: { PoolAccount } = {}
			if type(res.json.admin_pool) == "table" then
				for _, p in res.json.admin_pool do
					if type(p) == "table" and type(p.id) == "string" then
						table.insert(pool, {
							id = p.id,
							label = tostring(p.owner_name or p.id),
							provider = "anthropic",
							status = tostring(p.status or "active"),
							week_used_percent = if type(p.week_used_percent) == "number" then p.week_used_percent else nil,
							sign_in_due = p.sign_in_due == true,
							active = if type(p.active) == "number" then p.active else 0,
							max = if type(p.max) == "number" then p.max else 0,
							owner_name = if type(p.owner_name) == "string" then p.owner_name else nil,
							cooldown_until = if type(p["until"]) == "string" then p["until"] else nil,
						})
					end
				end
			end
			admin_pool_state:set(pool)
		end
		done_one()
	end, function(_err: any)
		done_one()
	end)
end

zeron.on_setting(function(id: string)
	if id == "token" then
		fetch_all()
	end
end)

local function resolve_approval(item: AttentionItem, decision: "granted" | "denied")
	local tok = get_token()
	if tok == "" or action_busy:peek() or not item.invocationId or not item.approval or not item.approval.requestEventId then
		return
	end
	action_busy:set(true)
	local url = `{BASE_URL}/api/sirvant/invocations/{item.invocationId}/approvals/{item.approval.requestEventId}/resolve`
	ui.fetch(url, {
		method = "POST",
		headers = auth_headers(tok),
		body = ui.json.encode({
			decision = decision,
			reason = if decision == "granted" then "Approved from Zeron" else "Denied from Zeron",
		}),
	}):after(function(res: any)
		action_busy:set(false)
		if res and res.ok then
			zeron.toast(if decision == "granted" then zeron.s("toast.approved") else zeron.s("toast.denied"))
			fetch_all()
		else
			local err_msg = if res and type(res.json) == "table" and res.json.error then tostring(res.json.error) else `HTTP {res and res.status or "?"}`
			zeron.toast(zeron.s("toast.error", { err = err_msg }))
		end
	end, function(err: any)
		action_busy:set(false)
		zeron.toast(zeron.s("toast.error", { err = tostring(err) }))
	end)
end

local function acknowledge_item(item: AttentionItem)
	local tok = get_token()
	if tok == "" or action_busy:peek() or not item.invocationId or not item.acknowledgment then
		return
	end
	action_busy:set(true)
	local url = `{BASE_URL}/api/sirvant/invocations/{item.invocationId}/attention/acknowledge`
	ui.fetch(url, {
		method = "POST",
		headers = auth_headers(tok),
		body = ui.json.encode({
			generation = item.acknowledgment.generation,
			reason = "Acknowledged from Zeron",
		}),
	}):after(function(res: any)
		action_busy:set(false)
		if res and res.ok then
			zeron.toast(zeron.s("toast.acked"))
			fetch_all()
		else
			local err_msg = if res and type(res.json) == "table" and res.json.error then tostring(res.json.error) else `HTTP {res and res.status or "?"}`
			zeron.toast(zeron.s("toast.error", { err = err_msg }))
		end
	end, function(err: any)
		action_busy:set(false)
		zeron.toast(zeron.s("toast.error", { err = tostring(err) }))
	end)
end

local function open_run_url(href: string?, inv_id: string?)
	if href and href ~= "" then
		zeron.open_url(`{BASE_URL}{href}`)
	elseif inv_id and inv_id ~= "" then
		zeron.open_url(`{BASE_URL}/sirvant/runs/{inv_id}`)
	else
		zeron.open_url(`{BASE_URL}/sirvant/runs`)
	end
end

-- ── Cards ────────────────────────────────────────────────────────────

local function AttentionCard(item: AttentionItem): Node
	local has_approval = item.approval ~= nil and item.approval.requestEventId ~= nil and item.invocationId ~= nil
	local has_ack = item.acknowledgment ~= nil and item.invocationId ~= nil
	return ui.column {
		w_full = true,
		gap = "$space.2",
		px = "$space.3",
		py = "$space.2",
		rounded = "$radius.md",
		bg = "$surface.sunken",
		border = 1,
		border_color = if item.category == "failed" or item.category == "blocked"
			then "$zeron.tone.danger.edge"
			elseif has_approval then "$zeron.tone.warning.edge"
			else "$border.subtle",
		ui.row {
			w_full = true,
			items = "center",
			justify = "between",
			gap = "$space.2",
			ui.row {
				grow = 1,
				min_w = 0,
				items = "center",
				gap = "$space.2",
				Badge { item.category, tone = category_tone(item.category), size = "sm" },
				FadeText {
					item.title,
					grow = 1,
					text_size = "$font.size.sm",
					weight = "$font.weight.medium",
					color = "$text.primary",
				},
			},
			Button {
				"Open",
				size = "xs",
				tone = "ghost",
				on_click = function()
					open_run_url(item.href, item.invocationId)
				end,
			},
		},
		ui.text {
			if has_approval and item.approval and item.approval.action
				then item.approval.action
				else (item.cause or item.summary),
			text_size = "$font.size.xs",
			color = "$text.secondary",
			wrap = true,
		},
		if has_approval or has_ack
			then ui.row {
				items = "center",
				gap = "$space.2",
				if has_approval
					then Button {
						"Approve",
						size = "xs",
						tone = "primary",
						disabled = function(): boolean
							return action_busy:get()
						end,
						on_click = function()
							resolve_approval(item, "granted")
						end,
					}
					else nil,
				if has_approval
					then Button {
						"Deny",
						size = "xs",
						tone = "danger",
						disabled = function(): boolean
							return action_busy:get()
						end,
						on_click = function()
							resolve_approval(item, "denied")
						end,
					}
					else nil,
				if has_ack
					then Button {
						"Acknowledge",
						size = "xs",
						tone = "secondary",
						disabled = function(): boolean
							return action_busy:get()
						end,
						on_click = function()
							acknowledge_item(item)
						end,
					}
					else nil,
			}
			else nil,
	}
end

local function InvocationCard(inv: InvocationItem): Node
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
		Badge { inv.status, tone = status_tone(inv.status), size = "sm" },
		Badge { inv.source, tone = "neutral", size = "sm" },
		ui.column {
			grow = 1,
			min_w = 0,
			gap = "$zeron.space.hair",
			FadeText {
				inv.title,
				text_size = "$font.size.sm",
				weight = "$font.weight.medium",
				color = "$text.primary",
			},
			if inv.summary ~= "" and inv.summary ~= inv.title
				then FadeText {
					inv.summary,
					text_size = "$font.size.xs",
					color = "$text.tertiary",
				}
				else nil,
		},
		Button {
			"Open",
			size = "xs",
			tone = "ghost",
			on_click = function()
				open_run_url(nil, inv.id)
			end,
		},
	}
end

local function PoolAccountCard(acc: PoolAccount): Node
	local pct = if type(acc.week_used_percent) == "number" then math.clamp(acc.week_used_percent, 0, 100) else nil
	local bar_tone: "accent" | "warning" | "danger" = if pct and pct >= 90
		then "danger"
		elseif pct and pct >= 75 then "warning"
		else "accent"
	return ui.column {
		w_full = true,
		gap = "$space.2",
		px = "$space.3",
		py = "$space.2",
		rounded = "$radius.md",
		bg = "$surface.sunken",
		border = 1,
		border_color = if acc.sign_in_due or acc.status == "cooldown" then "$zeron.tone.danger.edge" else "$border.subtle",
		ui.row {
			w_full = true,
			items = "center",
			justify = "between",
			gap = "$space.2",
			ui.row {
				items = "center",
				gap = "$space.2",
				ui.text {
					acc.label,
					text_size = "$font.size.sm",
					weight = "$font.weight.medium",
					color = "$text.primary",
				},
				Badge { acc.status, tone = if acc.status == "active" then "success" elseif acc.status == "cooldown" then "warning" else "neutral", size = "sm" },
				if acc.sign_in_due then Badge { "Sign-in due", tone = "danger", size = "sm" } else nil,
			},
			ui.text {
				if acc.max and acc.max > 0
					then `{acc.active or 0}/{acc.max} active`
					elseif pct then `{math.floor(pct + 0.5)}% week used`
					else acc.provider,
				font = "$font.mono",
				text_size = "$font.size.xs",
				color = "$text.tertiary",
			},
		},
		if pct ~= nil
			then ProgressBar {
				value = function(): number?
					return pct / 100
				end,
				tone = bar_tone,
				w_full = true,
			}
			else nil,
		if acc.cooldown_until
			then ui.text {
				`Cooldown until {acc.cooldown_until}`,
				font = "$font.mono",
				text_size = "$font.size.xs",
				color = "$zeron.tone.warning.ink",
			}
			else nil,
	}
end

-- ── Command ──────────────────────────────────────────────────────────

local function open_quick_modal()
	modal_open:set(true)
	fetch_all()
end

ui.command {
	id = "open",
	title = zeron.s("command.open"),
	menu = "View",
	key = function(): string
		local k = shortcut_setting:get()
		return if type(k) == "string" then k else "cmd+shift+s"
	end,
	run = open_quick_modal,
}

-- ── Titlebar Status Pill + Quick Triage Dialog ───────────────────────

zeron.place {
	at = "#titlebar-actions",
	before = function(): Node
		fetch_all()
		local elapsed = 0
		ui.every(5000, function()
			local w = zeron.window(true)
			if not w or not w.shown then
				return
			end
			local p = poll_setting:peek()
			local every_s = if type(p) == "number" then math.clamp(math.floor(p), 15, 300) else 30
			elapsed += 5
			if elapsed >= every_s then
				elapsed = 0
				fetch_all()
			end
		end)

		local pill = ui.computed(function(): { text: string, tone: string }
			if get_token() == "" then
				return { text = "sirvant: setup", tone = "neutral" }
			end
			local due = sign_in_due_count()
			local cnt = attention_count:get()
			if due > 0 then
				return { text = `sirvant: login due`, tone = "danger" }
			end
			if cnt > 0 then
				return { text = `sirvant: {cnt} need you`, tone = "warning" }
			end
			return { text = "sirvant: ok", tone = "success" }
		end)

		return ui.row {
			items = "center",
			ui.button {
				h = 24,
				px = "$space.2",
				rounded = "$radius.md",
				bg = "#00000000",
				hover = { bg = "$zeron.bar.hover" },
				active = { bg = "$zeron.bar.pressed" },
				cursor = "pointer",
				items = "center",
				gap = "$space.1",
				tooltip = zeron.s("tooltip"),
				on_click = open_quick_modal,
				ui.div {
					w = 7,
					h = 7,
					rounded = "$radius.full",
					bg = function(): string
						local t = pill:get().tone
						if t == "danger" then
							return "$zeron.tone.danger.ink"
						elseif t == "warning" then
							return "$zeron.tone.warning.ink"
						elseif t == "success" then
							return "$zeron.tone.success.ink"
						end
						return "$text.tertiary"
					end,
				},
				ui.text {
					function(): string
						return pill:get().text
					end,
					font = "$font.mono",
					text_size = "$font.size.xs",
					color = "$zeron.bar.ink",
					tabular = true,
				},
			},
			Dialog {
				open = modal_open,
				size = "lg",
				title = "Sirvant Quick Triage",
				dismissable = true,
				cancel = "Close",
				aside = {
					label = "Open Sirvant Web",
					on_click = function()
						zeron.open_url(`{BASE_URL}/sirvant/runs`)
					end,
				},
				confirm = {
					label = "Refresh",
					keep_open = true,
					busy = function(): boolean
						return loading_state:get()
					end,
					on_click = fetch_all,
				},
				build = function(): Node
					return ui.column {
						w_full = true,
						gap = "$space.3",
						ui.show(function(): boolean
							return conn_error:get() ~= nil
						end, ui.row {
							w_full = true,
							items = "center",
							justify = "between",
							gap = "$space.2",
							ui.text {
								function(): string
									return conn_error:get() or ""
								end,
								text_size = "$font.size.xs",
								color = "$zeron.tone.danger.ink",
								wrap = true,
							},
							Button {
								"Mint token",
								size = "xs",
								tone = "secondary",
								on_click = function()
									zeron.open_url(`{BASE_URL}/auth/mcp-token?label=sirvant-zeron`)
								end,
							},
						}),
						ui.show(function(): boolean
							return #attention_state:get() == 0
						end, ui.text {
							"All clear — no pending Sirvant approvals or failures.",
							text_size = "$font.size.sm",
							color = "$text.tertiary",
						}, ui.scroll {
							w_full = true,
							max_h = 340,
							ui.column {
								w_full = true,
								gap = "$space.2",
								ui.each(attention_state, AttentionCard, {
									key = function(it: AttentionItem): string
										return it.id
									end,
								}),
							},
						}),
					}
				end,
			},
		}
	end,
}

-- ── Full Sidebar Page ────────────────────────────────────────────────

zeron.page {
	id = "sirvant",
	title = zeron.t("title"),
	icon = "bot",
	build = function(_page: any): Node
		fetch_all()
		return ui.column {
			w_full = true,
			h_full = true,
			px = "$space.6",
			py = "$space.5",
			gap = "$space.4",
			ui.row {
				w_full = true,
				items = "center",
				justify = "between",
				ui.column {
					gap = "$zeron.space.hair",
					ui.text {
						"Sirvant Control Room",
						text_size = "$font.size.lg",
						weight = "$font.weight.semibold",
						color = "$text.primary",
					},
					ui.text {
						"Approvals, invocations, and server-side model account health on work.sirv.studio",
						text_size = "$font.size.sm",
						color = "$text.secondary",
					},
				},
				ui.row {
					items = "center",
					gap = "$space.2",
					Button {
						"Open Web",
						size = "sm",
						tone = "ghost",
						on_click = function()
							zeron.open_url(`{BASE_URL}/sirvant/runs`)
						end,
					},
					Button {
						"Refresh",
						size = "sm",
						tone = "secondary",
						busy = function(): boolean
							return loading_state:get()
						end,
						on_click = fetch_all,
					},
				},
			},
			ui.show(function(): boolean
				return conn_error:get() ~= nil
			end, ui.row {
				w_full = true,
				items = "center",
				justify = "between",
				px = "$space.3",
				py = "$space.2",
				rounded = "$radius.md",
				bg = "$zeron.tone.danger.wash",
				border = 1,
				border_color = "$zeron.tone.danger.edge",
				ui.text {
					function(): string
						return conn_error:get() or ""
					end,
					text_size = "$font.size.sm",
					color = "$zeron.tone.danger.ink",
				},
				Button {
					"Get MCP Token",
					size = "xs",
					tone = "secondary",
					on_click = function()
						zeron.open_url(`{BASE_URL}/auth/mcp-token?label=sirvant-zeron`)
					end,
				},
			}),
			Tabs {
				value = active_tab,
				rule = true,
				options = {
					{
						value = "attention",
						label = "Needs You",
						count = function(): number
							return attention_count:get()
						end,
					},
					{
						value = "runs",
						label = "Runs",
						count = function(): number
							return #invocations_state:get()
						end,
					},
					{
						value = "pool",
						label = "Model Pool",
						count = function(): number
							local pool = admin_pool_state:get()
							return if #pool > 0 then #pool else #accounts_state:get()
						end,
					},
				},
			},
			ui.scroll {
				w_full = true,
				grow = 1,
				min_h = 0,
				ui.column {
					w_full = true,
					gap = "$space.2",
					-- Tab 1: Attention
					ui.show(function(): boolean
						return active_tab:get() == "attention"
					end, ui.show(function(): boolean
						return #attention_state:get() == 0
					end, EmptyState {
						title = "All clear",
						body = "No pending Sirvant approvals, blocked runs, or failures.",
					}, ui.column {
						w_full = true,
						gap = "$space.2",
						ui.each(attention_state, AttentionCard, {
							key = function(it: AttentionItem): string
								return it.id
							end,
						}),
					})),
					-- Tab 2: Invocations
					ui.show(function(): boolean
						return active_tab:get() == "runs"
					end, ui.show(function(): boolean
						return #invocations_state:get() == 0
					end, EmptyState {
						title = "No runs loaded",
						body = "Click Refresh or configure your VibeQ MCP token in plugin settings.",
					}, ui.column {
						w_full = true,
						gap = "$space.2",
						ui.each(invocations_state, InvocationCard, {
							key = function(inv: InvocationItem): string
								return inv.id
							end,
						}),
					})),
					-- Tab 3: Model Pool
					ui.show(function(): boolean
						return active_tab:get() == "pool"
					end, ui.column {
						w_full = true,
						gap = "$space.3",
						ui.show(function(): boolean
							return #accounts_state:get() > 0
						end, ui.column {
							w_full = true,
							gap = "$space.2",
							ui.text {
								"Your Connected Sirvant Accounts",
								text_size = "$font.size.xs",
								weight = "$font.weight.medium",
								color = "$text.secondary",
							},
							ui.each(accounts_state, PoolAccountCard, {
								key = function(a: PoolAccount): string
									return "mine:" .. a.id
								end,
							}),
						}),
						ui.show(function(): boolean
							return #admin_pool_state:get() > 0
						end, ui.column {
							w_full = true,
							gap = "$space.2",
							ui.text {
								"Workspace Claude Pool (Admin)",
								text_size = "$font.size.xs",
								weight = "$font.weight.medium",
								color = "$text.secondary",
							},
							ui.each(admin_pool_state, PoolAccountCard, {
								key = function(a: PoolAccount): string
									return "pool:" .. a.id
								end,
							}),
						}),
					}),
				},
			},
		}
	end,
}
