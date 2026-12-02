--!strict
-- Prompt Chips v0.3.0:
-- 1. Toggleable single-line intent chips (click to add, click again to remove cleanly)
-- 2. Live /slash expanders as you type
-- 3. Built-in Chip Manager dialog (+ custom chips, hide/show built-ins)
-- 4. One-click Prompt Stash / Swap (Cmd+Shift+B / Ctrl+Shift+B)

local zeron = require("./zeron")("prompt-chips")
local Badge = require("@ds/badge").Badge
local Button = require("@ds/button")
local Dialog = require("@ds/dialog").Dialog
local FadeText = require("@ds/fade_text")
local Icon = require("@ds/icon")
local IconButton = require("@ds/icon_button").IconButton
local TextField = require("@ds/text_field")
local Tooltip = require("@ds/tooltip")

type Chip = {
	id: string,
	trigger: string,
	label: string,
	text: string,
	intent: boolean?,
	builtin: boolean?,
}

local STASH_KEY = "prompt_chips_stash"

local BUILTIN_CHIPS: { Chip } = {
	{
		id = "audit",
		trigger = "/audit",
		label = "Audit only",
		text = "Read-only investigation only: diagnose root cause and report concrete options. Do not edit files yet.",
		intent = true,
		builtin = true,
	},
	{
		id = "keep",
		trigger = "/keep",
		label = "Keep chrome",
		text = "Preserve existing app chrome, design-system primitives, and registries — touch only the specific area requested.",
		intent = true,
		builtin = true,
	},
	{
		id = "noland",
		trigger = "/noland",
		label = "Don't land",
		text = "Commit on a branch and stop for my review — do not land on dev or push.",
		builtin = true,
	},
	{
		id = "nogate",
		trigger = "/nogate",
		label = "No gates",
		text = "Small low-risk edit: skip heavy gates and task-tracker boilerplate.",
		builtin = true,
	},
	{
		id = "browser",
		trigger = "/browser",
		label = "Verify live",
		text = "Verify the fix live in the browser and attach a screenshot before reporting done.",
		intent = true,
		builtin = true,
	},
	{
		id = "short",
		trigger = "/short",
		label = "Short",
		text = "Keep the final reply ultra-concise and copy-ready (2-3 sentences max).",
		builtin = true,
	},
}

local show_bar_setting = zeron.setting("show_bar")
local slash_expand_setting = zeron.setting("slash_expand")
local screenshot_nudge_setting = zeron.setting("screenshot_nudge")
local stash_shortcut_setting = zeron.setting("stash_shortcut")

-- Persisted stores
local collapsed_store = zeron.store("collapsed", false)
local disabled_store = zeron.store("disabled_ids", {} :: { [string]: boolean })
local custom_store = zeron.store("user_chips", {} :: { Chip })

-- Reactive UI state
local collapsed_state = ui.state("prompt_chips.collapsed", collapsed_store:peek() == true)
local disabled_state = ui.state("prompt_chips.disabled", (function(): { [string]: boolean }
	local s = disabled_store:peek()
	return if type(s) == "table" then table.clone(s) else {}
end)())
local custom_state = ui.state("prompt_chips.custom", (function(): { Chip }
	local s = custom_store:peek()
	return if type(s) == "table" then table.clone(s) else {}
end)())

local manage_open = ui.state("prompt_chips.manage_open", false)
local new_label = ui.state("prompt_chips.new_label", "")
local new_trigger = ui.state("prompt_chips.new_trigger", "")
local new_text = ui.state("prompt_chips.new_text", "")

-- Keep local reactive states hydrated if persisted store loads after startup
ui.effect(function()
	local c = collapsed_store:get() == true
	if collapsed_state:peek() ~= c then
		collapsed_state:set(c)
	end
end)
ui.effect(function()
	local s = disabled_store:get()
	if type(s) == "table" then
		disabled_state:set(table.clone(s))
	end
end)
ui.effect(function()
	local s = custom_store:get()
	if type(s) == "table" then
		custom_state:set(table.clone(s))
	end
end)

local function trim(s: string): string
	return (string.gsub(string.gsub(s, "^%s+", ""), "%s+$", ""))
end

local function visible_chips(): { Chip }
	local dis = disabled_state:get()
	local out: { Chip } = {}
	for _, c in BUILTIN_CHIPS do
		if dis[c.id] ~= true then
			table.insert(out, c)
		end
	end
	for _, c in custom_state:get() do
		if type(c) == "table" and type(c.label) == "string" and type(c.text) == "string" then
			table.insert(out, c)
		end
	end
	return out
end

local function all_chips_for_expand(): { Chip }
	local out: { Chip } = {}
	for _, c in BUILTIN_CHIPS do
		table.insert(out, c)
	end
	for _, c in custom_state:get() do
		if type(c) == "table" and type(c.trigger) == "string" and type(c.text) == "string" then
			table.insert(out, c)
		end
	end
	return out
end

local function draft_contains(text: string, snippet: string): boolean
	return text ~= "" and snippet ~= "" and string.find(text, snippet, 1, true) ~= nil
end

local function strip_snippet(text: string, snippet: string): string
	local s, e = string.find(text, snippet, 1, true)
	if not s or not e then
		return text
	end
	local before = string.sub(text, 1, s - 1)
	local after = string.sub(text, e + 1)
	-- Clean up double blank lines or leading/trailing newline left behind
	local joined = before .. after
	joined = string.gsub(joined, "\n\n\n+", "\n\n")
	joined = string.gsub(joined, "^[\n ]+", "")
	joined = string.gsub(joined, "[\n ]+$", "")
	return joined
end

local function toggle_chip(chip: Chip)
	local d = zeron.draft()
	local sid = if d then d.session else nil
	local cur = if d and type(d.text) == "string" then d.text else ""
	if draft_contains(cur, chip.text) then
		local updated = strip_snippet(cur, chip.text)
		zeron.compose(updated, { replace = true, session = sid })
		zeron.toast(zeron.s("toast.removed", { label = chip.label }))
	else
		zeron.compose(chip.text, { session = sid })
		zeron.toast(zeron.s("toast.added", { label = chip.label }))
	end
end

local function swap_stash()
	local d = zeron.draft()
	local has_draft = d ~= nil and ((type(d.text) == "string" and trim(d.text) ~= "") or (type(d.attachments) == "table" and #d.attachments > 0))
	local has_stash = zeron.drafts()[STASH_KEY] ~= nil
	if not has_draft and not has_stash then
		return
	end
	zeron.swap_draft(STASH_KEY)
	if has_draft and has_stash then
		zeron.toast(zeron.s("toast.swapped"))
	elseif has_draft then
		zeron.toast(zeron.s("toast.stashed"))
	else
		zeron.toast(zeron.s("toast.restored"))
	end
end

local function set_builtin_enabled(id: string, enabled: boolean)
	local next_dis = table.clone(disabled_state:peek())
	if enabled then
		next_dis[id] = nil
	else
		next_dis[id] = true
	end
	disabled_state:set(next_dis)
	disabled_store:set(next_dis)
end

local function add_custom_chip()
	local lbl = trim(new_label:peek())
	local body = trim(new_text:peek())
	if lbl == "" or body == "" then
		return
	end
	local trig = trim(new_trigger:peek())
	if trig == "" then
		trig = "/" .. string.lower((string.gsub(lbl, "[^A-Za-z0-9]+", "")))
	elseif string.sub(trig, 1, 1) ~= "/" then
		trig = "/" .. string.lower(trig)
	else
		trig = string.lower(trig)
	end
	local list = table.clone(custom_state:peek())
	local id = `custom_{os.time()}_{#list + 1}`
	table.insert(list, {
		id = id,
		trigger = trig,
		label = lbl,
		text = body,
		builtin = false,
	})
	custom_state:set(list)
	custom_store:set(list)
	new_label:set("")
	new_trigger:set("")
	new_text:set("")
	zeron.toast(zeron.s("toast.saved_chip", { label = lbl }))
end

local function delete_custom_chip(chip: Chip)
	local list: { Chip } = {}
	for _, c in custom_state:peek() do
		if c.id ~= chip.id then
			table.insert(list, c)
		end
	end
	custom_state:set(list)
	custom_store:set(list)
	zeron.toast(zeron.s("toast.deleted_chip", { label = chip.label }))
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
	for _, chip in all_chips_for_expand() do
		if chip.trigger ~= "" and chip.trigger ~= "/" then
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

ui.command {
	id = "manage",
	title = zeron.s("manage"),
	menu = "Edit",
	run = function()
		manage_open:set(true)
	end,
}

ui.command {
	id = "stash",
	title = "Stash or swap prompt draft",
	menu = "Edit",
	key = function(): string
		local k = stash_shortcut_setting:get()
		return if type(k) == "string" then k else "cmd+shift+b"
	end,
	run = swap_stash,
}

local function ChipButton(chip: Chip, is_active: () -> boolean, is_suggested: () -> boolean): Node
	return ui.button {
		h = 20,
		px = "$space.2",
		py = 0,
		rounded = "$radius.full",
		bg = function(): string
			if is_active() then
				return "$zeron.tone.accent.wash"
			elseif is_suggested() then
				return "$zeron.tone.info.wash"
			end
			return "#00000000"
		end,
		border = 1,
		border_color = function(): string
			if is_active() then
				return "$zeron.tone.accent.edge"
			elseif is_suggested() then
				return "$zeron.tone.info.edge"
			end
			return "$border.subtle"
		end,
		color = function(): string
			if is_active() then
				return "$accent"
			elseif is_suggested() then
				return "$zeron.tone.info.ink"
			end
			return "$text.tertiary"
		end,
		hover = { bg = "$zeron.secondary.bg", color = "$text.primary", border_color = "$border" },
		active = { bg = "$zeron.secondary.hover", color = "$text.primary" },
		cursor = "pointer",
		shrink = 0,
		items = "center",
		justify = "center",
		gap = "$zeron.space.hair",
		tooltip = `{chip.trigger} — {chip.text}`,
		on_click = function()
			toggle_chip(chip)
		end,
		ui.show(is_active, Icon { name = "check", size = 10 }),
		ui.text {
			chip.label,
			wrap = false,
			shrink = 0,
			text_size = "$font.size.xs",
			line_height = 14,
			weight = "$font.weight.medium",
		},
	}
end

zeron.place {
	at = "#composer-toolbar",
	before = function(): Node
		local chips_computed = ui.computed(visible_chips)

		local draft_text = ui.computed(function(): string
			local d = zeron.draft()
			return if d and type(d.text) == "string" then d.text else ""
		end)

		local has_draft = ui.computed(function(): boolean
			local d = zeron.draft()
			if not d then
				return false
			end
			if type(d.text) == "string" and trim(d.text) ~= "" then
				return true
			end
			return type(d.attachments) == "table" and #d.attachments > 0
		end)

		local stashed_preview = ui.computed(function(): string?
			local st = zeron.drafts()[STASH_KEY]
			if not st then
				return nil
			end
			local txt = trim(st.text or "")
			if txt ~= "" then
				return string.sub(txt, 1, 60)
			end
			return "stashed attachments"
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

		return ui.column {
			w_full = true,
			ui.show(function(): boolean
				return show_bar_setting:get() ~= false
			end, ui.row {
				w_full = true,
				mt = "$space.1",
				px = "$zeron.space.snug",
				items = "center",
				gap = "$space.1",
				ui.button {
					w = 20,
					h = 20,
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
					Icon { name = "checklist", size = 12 },
				},
				ui.show(function(): boolean
					return not collapsed_state:get()
				end, ui.row {
					grow = 1,
					min_w = 0,
					items = "center",
					gap = "$space.1",
					overflow = "hidden",
					ui.each(chips_computed, function(chip: Chip): Node
						return ChipButton(
							chip,
							function(): boolean
								return draft_contains(draft_text:get(), chip.text)
							end,
							function(): boolean
								return chip.intent == true and is_short_screenshot:get()
							end
						)
					end, {
						key = function(chip: Chip): string
							return chip.id
						end,
					}),
					-- Edit / add custom chips button
					ui.button {
						w = 20,
						h = 20,
						p = 0,
						rounded = "$radius.full",
						bg = "#00000000",
						border = 1,
						border_color = "$border.subtle",
						hover = { bg = "$zeron.secondary.bg", color = "$text.primary", border_color = "$border" },
						color = "$text.tertiary",
						cursor = "pointer",
						shrink = 0,
						items = "center",
						justify = "center",
						tooltip = zeron.s("manage"),
						on_click = function()
							manage_open:set(true)
						end,
						ui.text { "+", wrap = false, shrink = 0, text_size = "$font.size.xs", line_height = 14 },
					},
				}),
				-- Stash / Restore draft pill (right side, only shown when draft or stash exists)
				ui.show(function(): boolean
					return stashed_preview:get() ~= nil or has_draft:get()
				end, ui.button {
					h = 20,
					px = "$space.2",
					py = 0,
					rounded = "$radius.full",
					bg = function(): string
						return if stashed_preview:get() ~= nil then "$zeron.tone.warning.wash" else "#00000000"
					end,
					border = 1,
					border_color = function(): string
						return if stashed_preview:get() ~= nil then "$zeron.tone.warning.edge" else "$border.subtle"
					end,
					color = function(): string
						return if stashed_preview:get() ~= nil then "$zeron.tone.warning.ink" else "$text.tertiary"
					end,
					hover = { bg = "$zeron.secondary.bg", color = "$text.primary" },
					cursor = "pointer",
					shrink = 0,
					items = "center",
					justify = "center",
					tooltip = Tooltip {
						function(): string
							local prev = stashed_preview:get()
							return if prev
								then `Restore or swap stashed draft: "{prev}" (Cmd+Shift+B)`
								else "Stash draft aside (Cmd+Shift+B)"
						end,
					},
					on_click = swap_stash,
					ui.text {
						function(): string
							return if stashed_preview:get() ~= nil then zeron.s("restore_stash") else zeron.s("stash")
						end,
						wrap = false,
						shrink = 0,
						text_size = "$font.size.xs",
						line_height = 14,
						weight = "$font.weight.medium",
					},
				}),
			}),
			-- Manage Chips Dialog (always mounted so menu command works even if bar is hidden)
			Dialog {
				open = manage_open,
				size = "md",
				title = zeron.s("manage"),
				body = "Toggle built-in intent chips or add your own /slash prompt snippets.",
				dismissable = true,
				cancel = "Done",
				build = function(): Node
					return ui.column {
						w_full = true,
						gap = "$space.3",
						-- Add custom chip form
						ui.column {
							w_full = true,
							gap = "$space.2",
							px = "$space.3",
							py = "$space.2",
							rounded = "$radius.md",
							bg = "$surface.sunken",
							border = 1,
							border_color = "$border.subtle",
							ui.row {
								w_full = true,
								gap = "$space.2",
								TextField {
									value = new_label,
									placeholder = "Label (e.g. Concise PR)",
									size = "sm",
									grow = 1,
								},
								TextField {
									value = new_trigger,
									placeholder = "/trigger (optional)",
									size = "sm",
									w = 130,
								},
							},
							TextField {
								value = new_text,
								placeholder = "Constraint text inserted when clicked or expanded…",
								size = "sm",
								w_full = true,
								on_commit = add_custom_chip,
							},
							ui.row {
								w_full = true,
								justify = "end",
								Button {
									"Add chip",
									size = "xs",
									tone = "primary",
									disabled = function(): boolean
										return trim(new_label:get()) == "" or trim(new_text:get()) == ""
									end,
									on_click = add_custom_chip,
								},
							},
						},
						-- Built-in chips toggle list
						ui.column {
							w_full = true,
							gap = "$space.1",
							ui.text {
								"Built-in chips",
								text_size = "$font.size.xs",
								weight = "$font.weight.medium",
								color = "$text.secondary",
							},
							table.unpack((function(): { Node }
								local rows: { Node } = {}
								for _, c in BUILTIN_CHIPS do
									table.insert(rows, ui.row {
										w_full = true,
										items = "center",
										justify = "between",
										gap = "$space.2",
										px = "$space.2",
										py = "$space.1",
										ui.row {
											grow = 1,
											min_w = 0,
											items = "center",
											gap = "$space.2",
											Badge { c.trigger, tone = "neutral", size = "sm" },
											FadeText {
												c.label,
												grow = 1,
												text_size = "$font.size.sm",
												color = "$text.primary",
											},
										},
										Button {
											ui.text {
												function(): string
													return if disabled_state:get()[c.id] == true then "Show" else "Hide"
												end,
											},
											size = "xs",
											tone = "ghost",
											on_click = function()
												set_builtin_enabled(c.id, disabled_state:peek()[c.id] == true)
											end,
										},
									})
								end
								return rows
							end)()),
						},
						-- Custom chips list
						ui.show(function(): boolean
							return #custom_state:get() > 0
						end, ui.column {
							w_full = true,
							gap = "$space.1",
							pt = "$space.2",
							border_sides = { 1, 0, 0, 0 },
							border_color = "$border.subtle",
							ui.text {
								"Your custom chips",
								text_size = "$font.size.xs",
								weight = "$font.weight.medium",
								color = "$text.secondary",
							},
							ui.each(custom_state, function(c: Chip): Node
								return ui.row {
									w_full = true,
									items = "center",
									justify = "between",
									gap = "$space.2",
									px = "$space.2",
									py = "$space.1",
									ui.row {
										grow = 1,
										min_w = 0,
										items = "center",
										gap = "$space.2",
										Badge { c.trigger, tone = "info", size = "sm" },
										FadeText {
											c.label,
											grow = 1,
											text_size = "$font.size.sm",
											color = "$text.primary",
										},
									},
									IconButton {
										icon = "trash-bin-minimalistic",
										label = "Delete chip",
										size = "sm",
										tone = "danger",
										on_click = function()
											delete_custom_chip(c)
										end,
									},
								}
							end, {
								key = function(c: Chip): string
									return c.id
								end,
							}),
						}),
					}
				end,
			},
		}
	end,
}
