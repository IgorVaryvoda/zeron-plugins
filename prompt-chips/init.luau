--!strict
-- Prompt Chips — one-click constraint chips & /slash expanders in Zeron's composer.

local zeron = require("./zeron")("prompt-chips")
local Icon = require("@ds/icon")

type Chip = {
	trigger: string,
	label: string,
	text: string,
	intent: boolean?,
}

local DEFAULT_CHIPS: { Chip } = {
	{
		trigger = "/dream",
		label = "Dream Team",
		text = "Use Dream Team split: Claude Opus 5.5 for frontend/UI, Gemini 4 Neon for backend/architecture. Do not use Codex.",
	},
	{
		trigger = "/coord",
		label = "Coordinator",
		text = "Coordinate landings through the active coordinator session; never run parallel typecheck/tests/gates outside the shared heavy queue.",
	},
	{
		trigger = "/keep",
		label = "Keep Chrome",
		text = "Preserve existing real app chrome, design-system primitives, and unified registries — do not invent custom Tailwind or off-palette colors.",
		intent = true,
	},
	{
		trigger = "/audit",
		label = "Audit Only",
		text = "Read-only investigation only: inspect, diagnose root cause, and report findings. Do not edit files yet.",
		intent = true,
	},
	{
		trigger = "/tdd",
		label = "Strict TDD",
		text = "Use red-green TDD testing observable behavior through public interfaces; mock only paid external APIs.",
	},
	{
		trigger = "/short",
		label = "Short Reply",
		text = "Keep the final reply ultra-concise and copy-ready (2-3 sentences max).",
	},
}

local show_bar_setting = zeron.setting("show_bar")
local slash_expand_setting = zeron.setting("slash_expand")
local screenshot_nudge_setting = zeron.setting("screenshot_nudge")
local custom_chips_setting = zeron.setting("custom_chips")

local collapsed_store = zeron.store("collapsed", false)
local collapsed_state = ui.state("prompt_chips.collapsed", collapsed_store:peek() == true)

local function trim(s: string): string
	return (string.gsub(string.gsub(s, "^%s+", ""), "%s+$", ""))
end

local function parse_custom_chips(raw: any): { Chip }
	local out: { Chip } = {}
	if type(raw) ~= "string" or raw == "" then
		return out
	end
	for part in string.gmatch(raw .. ";", "([^;]+);") do
		local entry = trim(part)
		if entry ~= "" then
			local eq = string.find(entry, "=", 1, true)
			if eq and eq > 1 then
				local trig = trim(string.sub(entry, 1, eq - 1))
				local rest = trim(string.sub(entry, eq + 1))
				if string.sub(trig, 1, 1) ~= "/" then
					trig = "/" .. trig
				end
				local sep = string.find(rest, "::", 1, true)
				local lbl, body
				if sep then
					lbl = trim(string.sub(rest, 1, sep - 1))
					body = trim(string.sub(rest, sep + 2))
				else
					lbl = string.sub(trig, 2)
					body = rest
				end
				if lbl ~= "" and body ~= "" then
					table.insert(out, { trigger = string.lower(trig), label = lbl, text = body })
				end
			end
		end
	end
	return out
end

local function all_chips(): { Chip }
	local out: { Chip } = {}
	for _, c in DEFAULT_CHIPS do
		table.insert(out, c)
	end
	for _, c in parse_custom_chips(custom_chips_setting:get()) do
		table.insert(out, c)
	end
	return out
end

local function append_chip(chip: Chip)
	local d = zeron.draft()
	local sid = if d then d.session else nil
	local cur = if d and type(d.text) == "string" then d.text else ""
	if string.find(cur, chip.text, 1, true) then
		return
	end
	zeron.compose(chip.text, { session = sid })
	zeron.toast(zeron.s("toast.added", { label = chip.label }))
end

-- Live /slash trigger expansion (e.g. "/dream " or standalone "/dream\n")
local last_expanded = ""
ui.effect(function()
	local d = zeron.draft()
	local enabled = slash_expand_setting:get() ~= false
	if not enabled or not d or type(d.text) ~= "string" or d.text == "" then
		last_expanded = ""
		return
	end
	local text = d.text
	if text == last_expanded then
		return
	end
	local chips = all_chips()
	for _, chip in chips do
		-- Match trigger at start or after whitespace, followed by a space or newline
		local trig_esc = string.gsub(chip.trigger, "([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
		local s, e = string.find(text, "^" .. trig_esc .. "[ \n]")
		local lead_ws = ""
		if not s then
			local ws_s, ws_e, ws = string.find(text, "([ \n])" .. trig_esc .. "[ \n]")
			if ws_s and ws_e and ws then
				s = ws_s
				e = ws_e
				lead_ws = ws
			end
		end
		if s and e then
			local trail = string.sub(text, e, e)
			local replaced = string.sub(text, 1, s - 1) .. lead_ws .. chip.text .. trail .. string.sub(text, e + 1)
			last_expanded = replaced
			zeron.compose(replaced, { replace = true, session = d.session })
			zeron.toast(zeron.s("toast.expanded", { trigger = chip.trigger }))
			return
		end
	end
end)

ui.command {
	id = "toggle",
	title = zeron.s("toggle"),
	menu = "View",
	run = function()
		local next_v = not collapsed_state:peek()
		collapsed_state:set(next_v)
		collapsed_store:set(next_v)
	end,
}

local function ChipButton(chip: Chip, emphasized: boolean): Node
	return ui.button {
		h = 22,
		px = "$space.2",
		rounded = "$radius.full",
		bg = if emphasized then "$zeron.tone.info.wash" else "$zeron.secondary.bg",
		border = 1,
		border_color = if emphasized then "$zeron.tone.info.edge" else "$border.subtle",
		color = if emphasized then "$zeron.tone.info.ink" else "$text.secondary",
		hover = { bg = "$zeron.secondary.hover", color = "$text.primary" },
		active = { bg = "$zeron.secondary.active" },
		cursor = "pointer",
		shrink = 0,
		items = "center",
		gap = "$space.1",
		tooltip = `{chip.trigger} — {chip.text}`,
		on_click = function()
			append_chip(chip)
		end,
		ui.text {
			chip.label,
			text_size = "$font.size.xs",
			weight = "$font.weight.medium",
		},
	}
end

zeron.place {
	at = "#composer-toolbar",
	before = function(): Node
		local chips_computed = ui.computed(function(): { Chip }
			return all_chips()
		end)

		local is_short_screenshot = ui.computed(function(): boolean
			if screenshot_nudge_setting:get() == false then
				return false
			end
			local d = zeron.draft()
			if not d then
				return false
			end
			local has_img = false
			if type(d.attachments) == "table" then
				for _, att in d.attachments do
					if type(att) == "table" and att.kind == "image" then
						has_img = true
						break
					end
				end
			end
			local txt = if type(d.text) == "string" then trim(d.text) else ""
			return has_img and #txt < 40
		end)

		return ui.show(function(): boolean
			return show_bar_setting:get() ~= false
		end, ui.row {
			w_full = true,
			mt = "$space.1",
			px = "$zeron.space.snug",
			items = "center",
			gap = "$space.1",
			overflow = "hidden",
			ui.button {
				h = 22,
				px = "$space.1",
				rounded = "$radius.md",
				bg = "#00000000",
				hover = { bg = "$hover", color = "$text.primary" },
				color = "$text.tertiary",
				cursor = "pointer",
				shrink = 0,
				items = "center",
				tooltip = zeron.s("toggle"),
				on_click = function()
					local next_v = not collapsed_state:peek()
					collapsed_state:set(next_v)
					collapsed_store:set(next_v)
				end,
				Icon { name = "checklist", size = 13 },
			},
			ui.show(function(): boolean
				return not collapsed_state:get()
			end, ui.row {
				grow = 1,
				min_w = 0,
				items = "center",
				gap = "$space.1",
				wrap = true,
				ui.show(function(): boolean
					return is_short_screenshot:get()
				end, ui.text {
					zeron.t("screenshot_hint"),
					text_size = "$font.size.xs",
					color = "$zeron.tone.info.ink",
					shrink = 0,
				}),
				ui.each(chips_computed, function(chip: Chip): Node
					return ChipButton(chip, chip.intent == true and is_short_screenshot:peek())
				end, {
					key = function(chip: Chip): string
						return chip.trigger .. ":" .. chip.label
					end,
				}),
			}),
		})
	end,
}
