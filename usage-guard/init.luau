--!strict
-- Usage Guard — live quota & reset countdown HUD in Zeron's title bar.
-- Filters out stale/expired windows from turned-off providers and lets you
-- Hide/Show any provider in one click (persisted across restarts).

local zeron = require("./zeron")("usage-guard")
local Badge = require("@ds/badge").Badge
local Button = require("@ds/button")
local Dialog = require("@ds/dialog").Dialog
local PrivateText = require("@ds/private_text")
local ProgressBar = require("@ds/progress").ProgressBar

type UsageWindow = {
	label: string,
	used: number?,
	remaining: number?,
	resets_at: number?,
}

type UsageRow = {
	provider: string,
	account: string,
	active: boolean?,
	plan: string?,
	fetched_at: number?,
	error: string?,
	windows: { UsageWindow }?,
}

type AccountRow = {
	provider: string,
	account: string,
	active: boolean?,
	switchable: boolean?,
	signed_out: boolean?,
	email: string?,
	name: string?,
	plan: string?,
}

local only_providers_setting = zeron.setting("only_providers")
local warn_below_setting = zeron.setting("warn_below")
local auto_rotate_setting = zeron.setting("auto_rotate")
local notify_auth_setting = zeron.setting("notify_auth")
local shortcut_setting = zeron.setting("shortcut")

local hidden_store = zeron.store("hidden_providers", {} :: { [string]: boolean })
local hidden_state = ui.state("usage_guard.hidden", (function(): { [string]: boolean }
	local saved = hidden_store:peek()
	return if type(saved) == "table" then table.clone(saved) else {}
end)())

local usage_state = ui.state("usage_guard.usage", {} :: { UsageRow })
local accounts_state = ui.state("usage_guard.accounts", {} :: { AccountRow })
local modal_open = ui.state("usage_guard.open", false)
local refreshing = ui.state("usage_guard.refreshing", false)
local now_tick = ui.state("usage_guard.now", os.time())

local svc = zeron.service()

local function trim(s: string): string
	return (string.gsub(string.gsub(s, "^%s+", ""), "%s+$", ""))
end

local function normalize_ts(ts: number?): number?
	if type(ts) ~= "number" or ts <= 0 then
		return nil
	end
	return if ts > 100000000000 then math.floor(ts / 1000) else math.floor(ts)
end

local function is_stale_window(w: UsageWindow, now_s: number): boolean
	local rst = normalize_ts(w.resets_at)
	-- A reset timestamp more than 5 minutes in the past means Zeron hasn't refreshed this disabled provider.
	return rst ~= nil and rst < (now_s - 300)
end

local function is_stale_usage(u: UsageRow, now_s: number): boolean
	local fetched = normalize_ts(u.fetched_at)
	if fetched ~= nil and (now_s - fetched) > (12 * 3600) then
		return true
	end
	if type(u.windows) == "table" and #u.windows > 0 then
		local any_fresh = false
		for _, w in u.windows do
			if not is_stale_window(w, now_s) then
				any_fresh = true
				break
			end
		end
		if not any_fresh then
			return true
		end
	end
	return false
end

local function is_provider_visible(provider: string, hidden_map: { [string]: boolean }, only_raw: any): boolean
	local p = string.lower(provider)
	if hidden_map[p] == true then
		return false
	end
	if type(only_raw) == "string" and trim(only_raw) ~= "" then
		for part in string.gmatch(only_raw .. ",", "([^,]+),") do
			local item = string.lower(trim(part))
			if item ~= "" and item == p then
				return true
			end
		end
		return false
	end
	return true
end

local function sync_prefs_to_service()
	svc:call("sync_prefs", {
		auto_rotate = auto_rotate_setting:peek() == true,
		notify_auth = notify_auth_setting:peek() ~= false,
		warn_below = warn_below_setting:peek(),
		hidden_providers = hidden_state:peek(),
		only_providers = if type(only_providers_setting:peek()) == "string" then only_providers_setting:peek() else "",
	}):after(nil, function(_err: any)
	end)
end

local function set_provider_hidden(provider: string, hide: boolean)
	local next_map = table.clone(hidden_state:peek())
	local p = string.lower(provider)
	if hide then
		next_map[p] = true
	else
		next_map[p] = nil
	end
	hidden_state:set(next_map)
	hidden_store:set(next_map)
	sync_prefs_to_service()
end

zeron.on_setting(function()
	sync_prefs_to_service()
end)

local function load_snapshot()
	zeron.usage():after(function(rows: any)
		if type(rows) == "table" then
			usage_state:set(rows :: { UsageRow })
		end
	end, function(_err: any)
	end)
	zeron.accounts():after(function(rows: any)
		if type(rows) == "table" then
			accounts_state:set(rows :: { AccountRow })
		end
	end, function(_err: any)
	end)
end

zeron.on("usage.changed", function()
	load_snapshot()
end)
zeron.on("usage.reset", function()
	load_snapshot()
end)
zeron.on("limit.hit", function()
	load_snapshot()
end)
zeron.on("account.switched", function()
	load_snapshot()
end)
zeron.on("account.signed_out", function()
	load_snapshot()
end)
zeron.on("login.expired", function()
	load_snapshot()
end)

svc:on("rotated", function(data: any)
	load_snapshot()
	if type(data) == "table" then
		zeron.toast(`Rotated {data.provider or "provider"} -> {data.account or ""}`)
	end
end)

local function format_reset(resets_at_ms: number?, now_s: number): string
	local target_s = normalize_ts(resets_at_ms)
	if not target_s then
		return ""
	end
	local left = target_s - now_s
	if left <= 0 then
		return "resetting"
	end
	if left < 3600 then
		return `{math.max(1, math.floor(left / 60))}m`
	end
	local hrs = math.floor(left / 3600)
	local mins = math.floor((left % 3600) / 60)
	if hrs < 24 then
		return if mins > 0 then `{hrs}h {mins}m` else `{hrs}h`
	end
	local days = math.floor(hrs / 24)
	local rem_h = hrs % 24
	return if rem_h > 0 then `{days}d {rem_h}h` else `{days}d`
end

local function refresh_now()
	if refreshing:peek() then
		return
	end
	refreshing:set(true)
	zeron.usage_refresh():after(function()
		refreshing:set(false)
		now_tick:set(os.time())
		load_snapshot()
		zeron.toast(zeron.s("toast.refreshed"))
	end, function(err: any)
		refreshing:set(false)
		local reason = zeron.reason(err)
		if reason == "paced" then
			zeron.toast(zeron.s("toast.paced"))
		else
			zeron.toast(zeron.s("toast.error", { err = tostring(err) }))
		end
	end)
end

local function switch_to(provider: string, account: string)
	zeron.switch_account({ provider = provider, account = account, when_idle = true }):after(function(res: any)
		local st = if type(res) == "table" then res.status else "switched"
		if st == "waiting" then
			zeron.toast(zeron.s("toast.waiting", { provider = provider }))
		else
			zeron.toast(zeron.s("toast.switched", { provider = provider, account = account }))
		end
		load_snapshot()
	end, function(err: any)
		zeron.toast(zeron.s("toast.error", { err = tostring(err) }))
	end)
end

local function open_dialog()
	modal_open:set(true)
	now_tick:set(os.time())
	load_snapshot()
end

ui.command {
	id = "open",
	title = zeron.s("command.open"),
	menu = "View",
	key = function(): string
		local k = shortcut_setting:get()
		return if type(k) == "string" then k else "cmd+shift+u"
	end,
	run = open_dialog,
}

type MergedCard = {
	key: string,
	provider: string,
	account: string,
	active: boolean,
	switchable: boolean,
	signed_out: boolean,
	stale: boolean,
	email: string?,
	plan: string?,
	error: string?,
	windows: { UsageWindow },
}

local function build_cards(usages: { UsageRow }, accounts: { AccountRow }, hidden_map: { [string]: boolean }, only_raw: any, now_s: number): ({ MergedCard }, { string })
	local by_key: { [string]: MergedCard } = {}
	local order: { string } = {}
	local hidden_seen: { [string]: boolean } = {}

	local function get_or_add(provider: string, account: string): MergedCard
		local k = `{provider}:{account}`
		if not by_key[k] then
			by_key[k] = {
				key = k,
				provider = provider,
				account = account,
				active = false,
				switchable = false,
				signed_out = false,
				stale = false,
				email = nil,
				plan = nil,
				error = nil,
				windows = {},
			}
			table.insert(order, k)
		end
		return by_key[k]
	end

	for _, a in accounts do
		if type(a) == "table" and type(a.provider) == "string" and type(a.account) == "string" then
			if not is_provider_visible(a.provider, hidden_map, only_raw) then
				hidden_seen[string.lower(a.provider)] = true
			else
				local c = get_or_add(a.provider, a.account)
				c.active = a.active == true
				c.switchable = a.switchable == true
				c.signed_out = a.signed_out == true
				c.email = a.email or a.name
				c.plan = a.plan or c.plan
			end
		end
	end

	for _, u in usages do
		if type(u) == "table" and type(u.provider) == "string" and type(u.account) == "string" then
			local stale = is_stale_usage(u, now_s)
			if not is_provider_visible(u.provider, hidden_map, only_raw) or stale then
				if hidden_map[string.lower(u.provider)] then
					hidden_seen[string.lower(u.provider)] = true
				end
			else
				local c = get_or_add(u.provider, u.account)
				if u.active then
					c.active = true
				end
				c.plan = u.plan or c.plan
				c.error = u.error
				c.stale = stale
				if type(u.windows) == "table" then
					local fresh_w: { UsageWindow } = {}
					for _, w in u.windows do
						if not is_stale_window(w, now_s) then
							table.insert(fresh_w, w)
						end
					end
					c.windows = fresh_w
				end
			end
		end
	end

	local out: { MergedCard } = {}
	for _, k in order do
		table.insert(out, by_key[k])
	end
	table.sort(out, function(a: MergedCard, b: MergedCard): boolean
		if a.active ~= b.active then
			return a.active
		end
		if a.provider ~= b.provider then
			return a.provider < b.provider
		end
		return a.account < b.account
	end)

	local hidden_list: { string } = {}
	for p in hidden_map do
		if hidden_map[p] == true then
			hidden_seen[p] = true
		end
	end
	for p in hidden_seen do
		if hidden_map[p] == true then
			table.insert(hidden_list, p)
		end
	end
	table.sort(hidden_list)
	return out, hidden_list
end

local function AccountCard(card: MergedCard): Node
	local thresh = warn_below_setting:peek()
	local warn_at = if type(thresh) == "number" then thresh else 15
	return ui.column {
		w_full = true,
		gap = "$space.2",
		px = "$space.3",
		py = "$space.2",
		rounded = "$radius.md",
		bg = "$surface.sunken",
		border = 1,
		border_color = if card.signed_out or card.error then "$zeron.tone.danger.edge" else "$border.subtle",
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
					card.provider,
					text_size = "$font.size.sm",
					weight = "$font.weight.medium",
					color = "$text.primary",
				},
				if card.active then Badge { zeron.t("dialog.active"), tone = "success", size = "sm" } else nil,
				if card.signed_out then Badge { "Signed out", tone = "danger", size = "sm" } else nil,
				if card.plan then Badge { card.plan, tone = "neutral", size = "sm" } else nil,
				if card.email
					then PrivateText {
						card.email,
						truncate = true,
						text_size = "$font.size.xs",
						color = "$text.tertiary",
					}
					else nil,
			},
			ui.row {
				items = "center",
				gap = "$space.1",
				shrink = 0,
				if not card.active and card.switchable and not card.signed_out
					then Button {
						zeron.t("dialog.switch"),
						size = "xs",
						tone = "secondary",
						on_click = function()
							switch_to(card.provider, card.account)
						end,
					}
					else nil,
				Button {
					"Hide",
					size = "xs",
					tone = "ghost",
					on_click = function()
						set_provider_hidden(card.provider, true)
						zeron.toast(`Hidden {card.provider} from Usage Guard`)
					end,
				},
			},
		},
		if card.error
			then ui.text {
				card.error,
				text_size = "$font.size.xs",
				color = "$zeron.tone.danger.ink",
				wrap = true,
			}
			else nil,
		if #card.windows > 0
			then ui.column {
				w_full = true,
				gap = "$space.2",
				table.unpack((function(): { Node }
					local rows: { Node } = {}
					for _, w in card.windows do
						local rem = if type(w.remaining) == "number"
							then math.clamp(w.remaining, 0, 100)
							elseif type(w.used) == "number" then math.clamp(100 - w.used, 0, 100)
							else 100
						local used_frac = math.clamp((100 - rem) / 100, 0, 1)
						local tone: "accent" | "warning" | "danger" = if rem <= 5
							then "danger"
							elseif rem <= warn_at then "warning"
							else "accent"
						local reset_txt = format_reset(w.resets_at, now_tick:peek())
						table.insert(rows, ui.column {
							w_full = true,
							gap = "$zeron.space.hair",
							ui.row {
								w_full = true,
								items = "center",
								justify = "between",
								ui.text {
									w.label or "Window",
									text_size = "$font.size.xs",
									color = "$text.secondary",
								},
								ui.text {
									if reset_txt ~= "" then `{math.floor(rem + 0.5)}% left · resets in {reset_txt}` else `{math.floor(rem + 0.5)}% left`,
									font = "$font.mono",
									text_size = "$font.size.xs",
									tabular = true,
									color = if rem <= warn_at then `$zeron.tone.{tone}.ink` else "$text.tertiary",
								},
							},
							ProgressBar {
								value = function(): number?
									return used_frac
								end,
								tone = tone,
								w_full = true,
							},
						})
					end
					return rows
				end)()),
			}
			else nil,
	}
end

zeron.place {
	at = "#titlebar-actions",
	before = function(): Node
		sync_prefs_to_service()
		load_snapshot()
		ui.every(30000, function()
			local w = zeron.window(true)
			if w and w.shown then
				now_tick:set(os.time())
				load_snapshot()
			end
		end)

		local view_computed = ui.computed(function(): { cards: { MergedCard }, hidden: { string } }
			local cards, hidden = build_cards(
				usage_state:get(),
				accounts_state:get(),
				hidden_state:get(),
				only_providers_setting:get(),
				now_tick:get()
			)
			return { cards = cards, hidden = hidden }
		end)

		local cards_computed = ui.computed(function(): { MergedCard }
			return view_computed:get().cards
		end)

		local hidden_computed = ui.computed(function(): { string }
			return view_computed:get().hidden
		end)

		local summary = ui.computed(function(): { text: string, tone: string }
			local usages = usage_state:get()
			local accounts = accounts_state:get()
			local hidden_map = hidden_state:get()
			local only_raw = only_providers_setting:get()
			local now_s = now_tick:get()
			local warn_v = warn_below_setting:get()
			local warn_at = if type(warn_v) == "number" then warn_v else 15

			local any_err = false
			for _, a in accounts do
				if a.active and a.signed_out and is_provider_visible(a.provider, hidden_map, only_raw) then
					any_err = true
				end
			end

			local lowest: number? = nil
			local lowest_reset: number? = nil
			local lowest_provider: string? = nil

			for _, u in usages do
				if u.active and is_provider_visible(u.provider, hidden_map, only_raw) and not is_stale_usage(u, now_s) then
					if u.error then
						any_err = true
					end
					if type(u.windows) == "table" then
						for _, w in u.windows do
							if not is_stale_window(w, now_s) then
								local rem = if type(w.remaining) == "number"
									then w.remaining
									elseif type(w.used) == "number" then (100 - w.used)
									else nil
								if rem ~= nil and (lowest == nil or rem < lowest) then
									lowest = rem
									lowest_reset = w.resets_at
									lowest_provider = u.provider
								end
							end
						end
					end
				end
			end

			if any_err and lowest == nil then
				return { text = "quota: auth issue", tone = "danger" }
			end
			if lowest == nil then
				return { text = "quota: —", tone = "neutral" }
			end
			local pct = math.floor(math.clamp(lowest, 0, 100) + 0.5)
			local rst = format_reset(lowest_reset, now_s)
			local short_p = if lowest_provider == "claude-code"
				then "claude"
				elseif lowest_provider == "antigravity" then "agy"
				else (lowest_provider or "quota")
			local label = if rst ~= "" then `{short_p} {pct}% · {rst}` else `{short_p} {pct}%`
			local tone = if any_err or pct <= 5
				then "danger"
				elseif pct <= warn_at then "warning"
				else "neutral"
			return { text = label, tone = tone }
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
						local t = summary:get().tone
						if t == "danger" then
							return "$zeron.tone.danger.ink"
						elseif t == "warning" then
							return "$zeron.tone.warning.ink"
						end
						return "$zeron.tone.success.ink"
					end,
				},
				ui.text {
					function(): string
						return summary:get().text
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
				title = zeron.t("dialog.title"),
				dismissable = true,
				cancel = zeron.t("dialog.close"),
				confirm = {
					label = zeron.t("dialog.refresh"),
					keep_open = true,
					busy = function(): boolean
						return refreshing:get()
					end,
					on_click = refresh_now,
				},
				build = function(): Node
					return ui.column {
						w_full = true,
						gap = "$space.2",
						ui.show(function(): boolean
							return #cards_computed:get() == 0
						end, ui.text {
							zeron.t("dialog.empty"),
							text_size = "$font.size.sm",
							color = "$text.tertiary",
						}, ui.scroll {
							w_full = true,
							max_h = 360,
							ui.column {
								w_full = true,
								gap = "$space.2",
								ui.each(cards_computed, AccountCard, {
									key = function(c: MergedCard): string
										return c.key
									end,
								}),
							},
						}),
						ui.show(function(): boolean
							return #hidden_computed:get() > 0
						end, ui.row {
							w_full = true,
							pt = "$space.2",
							border_sides = { 1, 0, 0, 0 },
							border_color = "$border.subtle",
							items = "center",
							gap = "$space.1",
							wrap = true,
							ui.text {
								"Hidden:",
								text_size = "$font.size.xs",
								color = "$text.tertiary",
							},
							ui.each(hidden_computed, function(p: string): Node
								return Button {
									`Show {p}`,
									size = "xs",
									tone = "ghost",
									on_click = function()
										set_provider_hidden(p, false)
									end,
								}
							end, {
								key = function(p: string): string
									return p
								end,
							}),
						}),
					}
				end,
			},
		}
	end,
}
