--!strict
-- Sirvant PR Radar — live open PRs, CI verdicts, review decisions & VibeQ task linkage.

local zeron = require("./zeron")("sirvant-pr-radar")
local Badge = require("@ds/badge").Badge
local Button = require("@ds/button")
local Dialog = require("@ds/dialog").Dialog
local FadeText = require("@ds/fade_text")
local Tabs = require("@ds/tabs")

local BASE_URL = "https://work.sirv.studio"

type PrItem = {
	number: number,
	title: string,
	url: string,
	branch: string,
	author: string,
	draft: boolean,
	verdict: string,
	reviewDecision: string,
	needsAttention: boolean,
	taskId: string?,
	taskTitle: string?,
	taskStatus: string?,
}

local token_setting = zeron.setting("token")
local notify_setting = zeron.setting("notify_failures")
local poll_setting = zeron.setting("poll_seconds")
local shortcut_setting = zeron.setting("shortcut")

local prs_state = ui.state("sirvant_pr.prs", {} :: { PrItem })
local counts_state = ui.state("sirvant_pr.counts", { openPrs = 0, failingPrs = 0, prsWithoutTasks = 0 })
local conn_error = ui.state("sirvant_pr.err", nil :: string?)
local loading = ui.state("sirvant_pr.loading", false)
local modal_open = ui.state("sirvant_pr.open", false)
local active_tab = ui.state("sirvant_pr.tab", "attention")

local prev_alert_state: { [number]: string } = {}
local hydrated = false

local function trim(s: string): string
	return (string.gsub(string.gsub(s, "^%s+", ""), "%s+$", ""))
end

local function get_token(): string
	local t = token_setting:peek()
	return if type(t) == "string" then trim(t) else ""
end

local function fetch_summary()
	local tok = get_token()
	if tok == "" then
		conn_error:set("Add your VibeQ MCP token in Settings -> Plugins -> Sirvant PR Radar.")
		return
	end
	if loading:peek() then
		return
	end
	loading:set(true)
	ui.fetch(`{BASE_URL}/api/github/summary`, {
		method = "GET",
		headers = {
			["Authorization"] = `Bearer {tok}`,
			["Accept"] = "application/json",
		},
	}):after(function(res: any)
		loading:set(false)
		if res and res.ok and type(res.json) == "table" then
			conn_error:set(nil)
			local raw_prs = if type(res.json.prs) == "table" then res.json.prs else {}
			local list: { PrItem } = {}
			for _, pr in raw_prs do
				if type(pr) == "table" and type(pr.number) == "number" then
					local checks = if type(pr.checks) == "table" then pr.checks else {}
					local task_obj = if type(pr.task) == "table" then pr.task else nil
					local verdict = tostring(checks.verdict or "unknown")
					local review = tostring(pr.reviewDecision or "")
					local item: PrItem = {
						number = pr.number,
						title = tostring(pr.title or `PR #{pr.number}`),
						url = tostring(pr.url or ""),
						branch = tostring(pr.branch or pr.headRefName or ""),
						author = tostring(pr.author or ""),
						draft = pr.draft == true,
						verdict = verdict,
						reviewDecision = review,
						needsAttention = pr.needsAttention == true,
						taskId = if task_obj and type(task_obj.id) == "string" then task_obj.id else nil,
						taskTitle = if task_obj and type(task_obj.title) == "string" then task_obj.title else nil,
						taskStatus = if task_obj and type(task_obj.status) == "string" then task_obj.status else nil,
					}
					table.insert(list, item)
					local sig = `{verdict}:{review}`
					if hydrated and prev_alert_state[item.number] ~= sig and notify_setting:peek() ~= false then
						if verdict == "failed" or review == "changes_requested" then
							pcall(function()
								zeron.notify {
									title = `PR #{item.number}: {if verdict == "failed" then "checks failed" else "changes requested"}`,
									body = item.title,
								}
							end)
						end
					end
					prev_alert_state[item.number] = sig
				end
			end
			prs_state:set(list)
			local c = if type(res.json.counts) == "table" then res.json.counts else {}
			counts_state:set({
				openPrs = if type(c.openPrs) == "number" then c.openPrs else #list,
				failingPrs = if type(c.failingPrs) == "number" then c.failingPrs else 0,
				prsWithoutTasks = if type(c.prsWithoutTasks) == "number" then c.prsWithoutTasks else 0,
			})
			hydrated = true
		elseif res and res.status == 401 then
			conn_error:set("Token or GitHub auth rejected (401). Check your VibeQ MCP token.")
		else
			conn_error:set(`GitHub summary failed (HTTP {res and res.status or "?"})`)
		end
	end, function(err: any)
		loading:set(false)
		conn_error:set(tostring(err))
	end)
end

zeron.on_setting(function(id: string)
	if id == "token" then
		fetch_summary()
	end
end)

local function open_dialog()
	modal_open:set(true)
	fetch_summary()
end

ui.command {
	id = "open",
	title = zeron.s("command.open"),
	menu = "View",
	key = function(): string
		local k = shortcut_setting:get()
		return if type(k) == "string" then k else "cmd+shift+g"
	end,
	run = open_dialog,
}

local function verdict_tone(v: string): "success" | "danger" | "warning" | "neutral"
	if v == "passed" or v == "success" then
		return "success"
	elseif v == "failed" or v == "failure" then
		return "danger"
	elseif v == "pending" or v == "running" then
		return "warning"
	end
	return "neutral"
end

local function PrRow(pr: PrItem): Node
	return ui.column {
		w_full = true,
		gap = "$space.1",
		px = "$space.3",
		py = "$space.2",
		rounded = "$radius.md",
		bg = "$surface.sunken",
		border = 1,
		border_color = if pr.verdict == "failed"
			then "$zeron.tone.danger.edge"
			elseif pr.needsAttention then "$zeron.tone.warning.edge"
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
				ui.text {
					`#{pr.number}`,
					font = "$font.mono",
					text_size = "$font.size.xs",
					color = "$text.tertiary",
					shrink = 0,
				},
				FadeText {
					pr.title,
					grow = 1,
					text_size = "$font.size.sm",
					weight = "$font.weight.medium",
					color = "$text.primary",
				},
			},
			ui.row {
				items = "center",
				gap = "$space.1",
				shrink = 0,
				if pr.taskId
					then Button {
						"Task",
						size = "xs",
						tone = "ghost",
						on_click = function()
							zeron.open_url(`{BASE_URL}/?task={pr.taskId}`)
						end,
					}
					else nil,
				if pr.url ~= ""
					then Button {
						"PR",
						size = "xs",
						tone = "secondary",
						on_click = function()
							zeron.open_url(pr.url)
						end,
					}
					else nil,
			},
		},
		ui.row {
			w_full = true,
			items = "center",
			gap = "$space.1",
			wrap = true,
			Badge { `CI: {pr.verdict}`, tone = verdict_tone(pr.verdict), size = "sm" },
			if pr.reviewDecision ~= ""
				then Badge {
					pr.reviewDecision,
					tone = if pr.reviewDecision == "approved"
						then "success"
						elseif pr.reviewDecision == "changes_requested" then "danger"
						else "neutral",
					size = "sm",
				}
				else nil,
			if pr.draft then Badge { "draft", tone = "neutral", size = "sm" } else nil,
			if pr.taskTitle then Badge { pr.taskTitle, tone = "info", size = "sm" } elseif not pr.draft then Badge { "unlinked", tone = "warning", size = "sm" } else nil,
			if pr.branch ~= ""
				then ui.text {
					pr.branch,
					font = "$font.mono",
					text_size = "$font.size.xs",
					color = "$text.tertiary",
				}
				else nil,
		},
	}
end

zeron.place {
	at = "#titlebar-actions",
	before = function(): Node
		fetch_summary()
		local elapsed = 0
		ui.every(10000, function()
			local w = zeron.window(true)
			if not w or not w.shown then
				return
			end
			local p = poll_setting:peek()
			local every_s = if type(p) == "number" then math.clamp(math.floor(p), 30, 300) else 60
			elapsed += 10
			if elapsed >= every_s then
				elapsed = 0
				fetch_summary()
			end
		end)

		local attention_prs = ui.computed(function(): { PrItem }
			local out: { PrItem } = {}
			for _, pr in prs_state:get() do
				if pr.needsAttention then
					table.insert(out, pr)
				end
			end
			return out
		end)

		local pill = ui.computed(function(): { text: string, tone: string }
			if get_token() == "" then
				return { text = "PRs: setup", tone = "neutral" }
			end
			local c = counts_state:get()
			local att = #attention_prs:get()
			if c.failingPrs > 0 then
				return { text = `PRs: {c.failingPrs} fail · {c.openPrs} open`, tone = "danger" }
			end
			if att > 0 then
				return { text = `PRs: {att} attn · {c.openPrs} open`, tone = "warning" }
			end
			return { text = `PRs: {c.openPrs} open`, tone = if c.openPrs > 0 then "success" else "neutral" }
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
				on_click = open_dialog,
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
				title = "Sirvant PR Radar",
				dismissable = true,
				cancel = "Close",
				confirm = {
					label = "Refresh",
					keep_open = true,
					busy = function(): boolean
						return loading:get()
					end,
					on_click = fetch_summary,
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
									zeron.open_url(`{BASE_URL}/auth/mcp-token?label=sirvant-pr-radar`)
								end,
							},
						}),
						Tabs {
							value = active_tab,
							rule = true,
							options = {
								{
									value = "attention",
									label = "Needs Attention",
									count = function(): number
										return #attention_prs:get()
									end,
								},
								{
									value = "all",
									label = "All Open",
									count = function(): number
										return #prs_state:get()
									end,
								},
							},
						},
						ui.scroll {
							w_full = true,
							max_h = 340,
							ui.column {
								w_full = true,
								gap = "$space.2",
								ui.show(function(): boolean
									return active_tab:get() == "attention"
								end, ui.show(function(): boolean
									return #attention_prs:get() == 0
								end, ui.text {
									"No PRs currently failing checks or requesting changes.",
									text_size = "$font.size.sm",
									color = "$text.tertiary",
								}, ui.column {
									w_full = true,
									gap = "$space.2",
									ui.each(attention_prs, PrRow, {
										key = function(pr: PrItem): string
											return tostring(pr.number)
										end,
									}),
								}), ui.show(function(): boolean
									return #prs_state:get() == 0
								end, ui.text {
									"No open pull requests.",
									text_size = "$font.size.sm",
									color = "$text.tertiary",
								}, ui.column {
									w_full = true,
									gap = "$space.2",
									ui.each(prs_state, PrRow, {
										key = function(pr: PrItem): string
											return tostring(pr.number)
										end,
									}),
								})),
							},
						},
					}
				end,
			},
		}
	end,
}
