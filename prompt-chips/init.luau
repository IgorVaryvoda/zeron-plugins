--!strict
-- Prompt Chips — crisp single-line intent chips & /slash expanders in Zeron's composer.
-- Focuses exclusively on per-prompt overrides (not rules/skills already invoked automatically).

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
		trigger = "/audit",
		label = "Audit only",
		text = "Read-only investigation only: diagnose root cause and report concrete options. Do not edit files yet.",
		intent = true,
	},
	{
		trigger = "/keep",
		label = "Keep chrome",
		text = "Preserve existing app chrome, design-system primitives, and registries — touch only the specific area requested.",
		intent = true,
	},
	{
		trigger = "/noland",
		label = "Don't land",
		text = "Commit on a branch and stop for my review — do not land on dev or push.",
	},
	{
		trigger = "/nogate",
		label = "No gates",
		text = "Small low-risk edit: skip heavy gates and VibeQ boilerplate.",
	},
	{
		trigger = "/browser",
		label = "Verify live",
		text = "Verify the fix live in the browser and attach a screenshot before reporting done.",
		intent = true,
	},
	{
		trigger = "/short",
		label = "Short",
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

-- Live /slash trigger expansion (e.g. "/audit " or "/noland\n")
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

local function ChipButton(chip: Chip, emphasized: () -> boolean): Node
	return ui.button {
		h = 22,
		px = "$space.2",
		py = 0,
		rounded = "$radius.md",
		bg = function(): string
			return if emphasized() then "$zeron.tone.info.wash" else "#00000000"
		end,
		border = 1,
		border_color = function(): string
			return if emphasized() then "$zeron.tone.info.edge" else "$border.subtle"
		end,
		color = function(): string
			return if emphasized() then "$zeron.tone.info.ink" else "$text.tertiary"
		end,
		hover = { bg = "$zeron.secondary.bg", color = "$text.primary", border_color = "$border" },
		active = { bg = "$zeron.secondary.hover", color = "$text.primary" },
		cursor = "pointer",
		shrink = 0,
		items = "center",
		justify = "center",
		tooltip = `{chip.trigger} — {chip.text}`,
		on_click = function()
			append_chip(chip)
		end,
		ui.text {
			chip.label,
			wrap = false,
			shrink = 0,
			text_size = "$font.size.xs",
			line_height = 16,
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
			ui.button {
				w = 22,
				h = 22,
				p = 0,
				rounded = "$radius.md",
				bg = "#00000000",
				hover = { bg = "$hover", color = "$text.primary" },
				color = "$text.tertiary",
				cursor = "pointer",
				shrink = 0,
				items = "center",
				justify = "center",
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
				ui.each(chips_computed, function(chip: Chip): Node
					return ChipButton(chip, function(): boolean
						return chip.intent == true and is_short_screenshot:get()
					end)
				end, {
					key = function(chip: Chip): string
						return chip.trigger .. ":" .. chip.label
					end,
				}),
			}),
		})
	end,
}
