--!strict
-- Sirvant PR Radar — actionable open PR, CI verdict & Sirvant review HUD.
-- Trigger live Sirvant PR reviews or drop a PR-fix prompt straight into chat.

local zeron = require("./zeron")("sirvant-pr-radar")
local Badge = require("@ds/badge").Badge
local Button = require("@ds/button")
local Dialog = require("@ds/dialog").Dialog
local FadeText = require("@ds/fade_text")
local SearchField = require("@ds/search_field")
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
local active_tab = ui.state("sirvant_pr.tab", "broken")
local search_query = ui.state("sirvant_pr.search", "")
local reviewing_pr = ui.state("sirvant_pr.reviewing", nil :: number?)

local prev_alert_state: { [number]: string } = {}
local hydrated = false

local function trim(s: string): string
	return (string.gsub(string.gsub(s, "^%s+", ""), "%s+$", ""))
end

local function get_token(): string
	local t = token_setting:peek()
	return if type(t) == "string" then trim(t) else ""
end

local function is_broken(pr: PrItem): boolean
	return pr.verdict == "failed" or pr.verdict == "failure" or pr.reviewDecision == "changes_requested"
end

local function is_ready(pr: PrItem): boolean
	return not pr.draft and (pr.verdict == "passed" or pr.verdict == "success") and pr.reviewDecision ~= "changes_requested"
end

local function sort_rank(pr: PrItem): number
	if pr.verdict == "failed" or pr.verdict == "failure" then
		return 1
	elseif pr.reviewDecision == "changes_requested" then
		return 2
	elseif pr.verdict == "running" or pr.verdict == "pending" then
		return 3
	elseif not pr.draft and (pr.verdict == "passed" or pr.verdict == "success") then
		return 4
	elseif pr.draft then
		return 6
	end
	return 5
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
					local verdict = tostring(checks.verdict or "none")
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
			table.sort(list, function(a: PrItem, b: PrItem): boolean
				local ra, rb = sort_rank(a), sort_rank(b)
				if ra ~= rb then
					return ra < rb
				end
				return a.number > b.number
			end)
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

local function trigger_sirvant_review(pr: PrItem)
	local tok = get_token()
	if tok == "" or reviewing_pr:peek() ~= nil then
		return
	end
	reviewing_pr:set(pr.number)
	ui.fetch(`{BASE_URL}/api/github/pr-review`, {
		method = "POST",
		headers = {
			["Authorization"] = `Bearer {tok}`,
			["Content-Type"] = "application/json",
			["Accept"] = "application/json",
		},
		body = ui.json.encode({ number = pr.number }),
	}):after(function(res: any)
		reviewing_pr:set(nil)
		if res and res.ok then
			local dup = type(res.json) == "table" and res.json.duplicate == true
			zeron.toast(if dup then `Sirvant review already running for PR #{pr.number}` else `Started Sirvant review for PR #{pr.number}`)
		else
			local msg = if res and type(res.json) == "table" and res.json.error then tostring(res.json.error) else `HTTP {res and res.status or "?"}`
			zeron.toast(`PR #{pr.number}: {msg}`)
		end
	end, function(err: any)
		reviewing_pr:set(nil)
		zeron.toast(`PR review failed: {tostring(err)}`)
	end)
end

local function compose_pr_action(pr: PrItem)
	local target = if pr.url ~= "" then pr.url else `PR #{pr.number}`
	local branch_part = if pr.branch ~= "" then ` (branch \`{pr.branch}\`)` else ""
	local prompt
	if is_broken(pr) then
		prompt = `Fix {target}{branch_part}: inspect failing checks and Sirvant review findings, fix with TDD, and monitor until green.`
	elseif is_ready(pr) then
		prompt = `Check {target}{branch_part}: verify Sirvant review & checks are clean and merge if ready.`
	else
		prompt = `Inspect {target}{branch_part}: check CI/review status and handle any remaining findings.`
	end
	zeron.compose(prompt)
	modal_open:set(false)
	zeron.toast(`Added PR #{pr.number} prompt to composer`)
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

local function matches_query(pr: PrItem, q: string): boolean
	if q == "" then
		return true
	end
	local lq = string.lower(q)
	if string.find(tostring(pr.number), lq, 1, true) then
		return true
	end
	if string.find(string.lower(pr.title), lq, 1, true) then
		return true
	end
	if pr.branch ~= "" and string.find(string.lower(pr.branch), lq, 1, true) then
		return true
	end
	if pr.taskTitle and string.find(string.lower(pr.taskTitle), lq, 1, true) then
		return true
	end
	return false
end

local function PrRow(pr: PrItem): Node
	local broken = is_broken(pr)
	local ready = is_ready(pr)
	return ui.column {
		w_full = true,
		gap = "$space.2",
		px = "$space.3",
		py = "$space.2",
		rounded = "$radius.md",
		bg = "$surface.sunken",
		border = 1,
		border_color = if broken
			then "$zeron.tone.danger.edge"
			elseif ready then "$zeron.tone.success.edge"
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
				Button {
					if broken then "Fix in chat" elseif ready then "Merge in chat" else "To chat",
					size = "xs",
					tone = if broken then "primary" else "secondary",
					on_click = function()
						compose_pr_action(pr)
					end,
				},
				Button {
					"Sirvant",
					size = "xs",
					tone = "ghost",
					busy = function(): boolean
						return reviewing_pr:get() == pr.number
					end,
					disabled = function(): boolean
						local r = reviewing_pr:get()
						return r ~= nil and r ~= pr.number
					end,
					on_click = function()
						trigger_sirvant_review(pr)
					end,
				},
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
						tone = "ghost",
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
			if pr.taskTitle then Badge { pr.taskTitle, tone = "info", size = "sm" } else nil,
			if pr.branch ~= ""
				then FadeText {
					pr.branch,
					grow = 1,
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

		local broken_prs = ui.computed(function(): { PrItem }
			local q = trim(search_query:get())
			local out: { PrItem } = {}
			for _, pr in prs_state:get() do
				if is_broken(pr) and matches_query(pr, q) then
					table.insert(out, pr)
				end
			end
			return out
		end)

		local ready_prs = ui.computed(function(): { PrItem }
			local q = trim(search_query:get())
			local out: { PrItem } = {}
			for _, pr in prs_state:get() do
				if is_ready(pr) and matches_query(pr, q) then
					table.insert(out, pr)
				end
			end
			return out
		end)

		local all_filtered = ui.computed(function(): { PrItem }
			local q = trim(search_query:get())
			local out: { PrItem } = {}
			for _, pr in prs_state:get() do
				if matches_query(pr, q) then
					table.insert(out, pr)
				end
			end
			return out
		end)

		local broken_total = ui.computed(function(): number
			local n = 0
			for _, pr in prs_state:get() do
				if is_broken(pr) then
					n += 1
				end
			end
			return n
		end)

		local pill = ui.computed(function(): { text: string, tone: string }
			if get_token() == "" then
				return { text = "PRs: setup", tone = "neutral" }
			end
			local c = counts_state:get()
			local b = broken_total:get()
			if b > 0 then
				return { text = `PRs: {b} fail · {c.openPrs} open`, tone = "danger" }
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
						SearchField {
							value = search_query,
							placeholder = "Filter by #number, title, or branch…",
							size = "sm",
							w_full = true,
						},
						Tabs {
							value = active_tab,
							rule = true,
							options = {
								{
									value = "broken",
									label = "Failing / Changes",
									count = function(): number
										return #broken_prs:get()
									end,
								},
								{
									value = "ready",
									label = "Ready",
									count = function(): number
										return #ready_prs:get()
									end,
								},
								{
									value = "all",
									label = "All Open",
									count = function(): number
										return #all_filtered:get()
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
									return active_tab:get() == "broken"
								end, ui.show(function(): boolean
									return #broken_prs:get() == 0
								end, ui.text {
									"No failing checks or requested changes.",
									text_size = "$font.size.sm",
									color = "$text.tertiary",
								}, ui.column {
									w_full = true,
									gap = "$space.2",
									ui.each(broken_prs, PrRow, {
										key = function(pr: PrItem): string
											return tostring(pr.number)
										end,
									}),
								})),
								ui.show(function(): boolean
									return active_tab:get() == "ready"
								end, ui.show(function(): boolean
									return #ready_prs:get() == 0
								end, ui.text {
									"No passing non-draft PRs right now.",
									text_size = "$font.size.sm",
									color = "$text.tertiary",
								}, ui.column {
									w_full = true,
									gap = "$space.2",
									ui.each(ready_prs, PrRow, {
										key = function(pr: PrItem): string
											return tostring(pr.number)
										end,
									}),
								})),
								ui.show(function(): boolean
									return active_tab:get() == "all"
								end, ui.show(function(): boolean
									return #all_filtered:get() == 0
								end, ui.text {
									"No matching open pull requests.",
									text_size = "$font.size.sm",
									color = "$text.tertiary",
								}, ui.column {
									w_full = true,
									gap = "$space.2",
									ui.each(all_filtered, PrRow, {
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
