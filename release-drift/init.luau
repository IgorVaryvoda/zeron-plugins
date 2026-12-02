--!strict
-- Release Drift — live production release-manifest vs git branch drift HUD.

local zeron = require("./zeron")("release-drift")
local Badge = require("@ds/badge").Badge
local Dialog = require("@ds/dialog").Dialog
local FadeText = require("@ds/fade_text")

type CommitItem = {
	sha: string,
	subject: string,
}

type DriftState = {
	checked_at: number,
	manifest_url: string,
	prod_sha: string,
	prod_short: string,
	version_label: string,
	repo: string?,
	main_ref: string,
	staging_ref: string,
	dev_ref: string,
	behind_main: number?,
	behind_staging: number?,
	behind_dev: number?,
	commits: { CommitItem },
	err: string?,
}

local EMPTY: DriftState = {
	checked_at = 0,
	manifest_url = "https://www.sirv.studio/api/release-manifest",
	prod_sha = "",
	prod_short = "",
	version_label = "",
	repo = nil,
	main_ref = "origin/main",
	staging_ref = "origin/staging",
	dev_ref = "origin/dev",
	behind_main = nil,
	behind_staging = nil,
	behind_dev = nil,
	commits = {},
	err = nil,
}

local manifest_url_setting = zeron.setting("manifest_url")
local repo_path_setting = zeron.setting("repo_path")
local main_ref_setting = zeron.setting("main_ref")
local staging_ref_setting = zeron.setting("staging_ref")
local dev_ref_setting = zeron.setting("dev_ref")
local poll_min_setting = zeron.setting("poll_minutes")
local shortcut_setting = zeron.setting("shortcut")

local drift_state = ui.state("release_drift.state", EMPTY)
local modal_open = ui.state("release_drift.open", false)
local loading = ui.state("release_drift.loading", false)

local svc = zeron.service()

local function check_now(notify_toast: boolean?)
	if loading:peek() then
		return
	end
	loading:set(true)
	svc:call("check", {
		manifest_url = manifest_url_setting:peek(),
		repo_path = repo_path_setting:peek(),
		main_ref = main_ref_setting:peek(),
		staging_ref = staging_ref_setting:peek(),
		dev_ref = dev_ref_setting:peek(),
	}, { timeout = 25 }):after(function(res: any)
		loading:set(false)
		if type(res) == "table" then
			res.err = nil
			drift_state:set(res :: DriftState)
			if notify_toast then
				zeron.toast(zeron.s("toast.refreshed"))
			end
		end
	end, function(err: any)
		loading:set(false)
		local cur = table.clone(drift_state:peek())
		cur.err = tostring(err)
		drift_state:set(cur)
		if notify_toast then
			zeron.toast(zeron.s("toast.error", { err = tostring(err) }))
		end
	end)
end

svc:on("updated", function(res: any)
	if type(res) == "table" then
		res.err = nil
		drift_state:set(res :: DriftState)
	end
end)

zeron.on_setting(function()
	check_now(false)
end)

local function open_dialog()
	modal_open:set(true)
	check_now(false)
end

ui.command {
	id = "open",
	title = zeron.s("command.open"),
	menu = "View",
	key = function(): string
		local k = shortcut_setting:get()
		return if type(k) == "string" then k else "cmd+shift+d"
	end,
	run = open_dialog,
}

local function CommitRow(c: CommitItem): Node
	return ui.row {
		w_full = true,
		items = "center",
		gap = "$space.2",
		px = "$space.2",
		py = "$space.1",
		ui.text {
			c.sha,
			font = "$font.mono",
			text_size = "$font.size.xs",
			color = "$text.tertiary",
			shrink = 0,
		},
		FadeText {
			c.subject,
			grow = 1,
			text_size = "$font.size.sm",
			color = "$text.primary",
		},
	}
end

zeron.place {
	at = "#titlebar-actions",
	before = function(): Node
		check_now(false)
		local elapsed_s = 0
		ui.every(30000, function()
			local w = zeron.window(true)
			if not w or not w.shown then
				return
			end
			local m = poll_min_setting:peek()
			local interval_s = (if type(m) == "number" then math.clamp(math.floor(m), 1, 60) else 5) * 60
			elapsed_s += 30
			if elapsed_s >= interval_s then
				elapsed_s = 0
				check_now(false)
			end
		end)

		local pill = ui.computed(function(): { text: string, tone: string }
			local st = drift_state:get()
			if st.err and st.prod_short == "" then
				return { text = "prod: offline", tone = "danger" }
			end
			if st.prod_short == "" then
				return { text = "prod: …", tone = "neutral" }
			end
			if st.behind_main and st.behind_main > 0 then
				return { text = `prod: -{st.behind_main} main`, tone = "warning" }
			end
			if st.behind_staging ~= nil or st.behind_dev ~= nil then
				local s = st.behind_staging or 0
				local d = st.behind_dev or 0
				if s == 0 and d == 0 then
					return { text = "prod: synced", tone = "success" }
				end
				if s > 0 and d > 0 then
					return { text = `prod: -{s} stg · -{d} dev`, tone = "info" }
				end
				if d > 0 then
					return { text = `prod: -{d} dev`, tone = "info" }
				end
				return { text = `prod: -{s} stg`, tone = "info" }
			end
			return { text = `prod: {st.prod_short}`, tone = "neutral" }
		end)

		local commits_computed = ui.computed(function(): { CommitItem }
			return drift_state:get().commits or {}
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
						elseif t == "info" then
							return "$zeron.tone.info.ink"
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
				title = zeron.t("dialog.title"),
				dismissable = true,
				cancel = zeron.t("dialog.close"),
				aside = {
					label = zeron.t("dialog.open_manifest"),
					on_click = function()
						local u = drift_state:peek().manifest_url
						if u ~= "" then
							zeron.open_url(u)
						end
					end,
				},
				confirm = {
					label = zeron.t("dialog.refresh"),
					keep_open = true,
					busy = function(): boolean
						return loading:get()
					end,
					on_click = function()
						check_now(true)
					end,
				},
				build = function(): Node
					return ui.column {
						w_full = true,
						gap = "$space.3",
						ui.show(function(): boolean
							return drift_state:get().err ~= nil
						end, ui.text {
							function(): string
								return drift_state:get().err or ""
							end,
							text_size = "$font.size.xs",
							color = "$zeron.tone.danger.ink",
							wrap = true,
						}),
						-- Deployed production summary card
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
								items = "center",
								justify = "between",
								gap = "$space.2",
								ui.text {
									function(): string
										local st = drift_state:get()
										if st.version_label ~= "" then
											return st.version_label
										end
										return "Production"
									end,
									text_size = "$font.size.sm",
									weight = "$font.weight.medium",
									color = "$text.primary",
								},
								ui.text {
									function(): string
										local s = drift_state:get().prod_short
										return if s ~= "" then s else "—"
									end,
									font = "$font.mono",
									text_size = "$font.size.xs",
									color = "$text.secondary",
								},
							},
							ui.row {
								w_full = true,
								items = "center",
								gap = "$space.2",
								wrap = true,
								ui.show(function(): boolean
									return drift_state:get().behind_main ~= nil
								end, Badge {
									function(): string
										local st = drift_state:get()
										local n = st.behind_main or 0
										return if n == 0 then `{st.main_ref}: synced` else `{st.main_ref}: +{n} ahead`
									end,
									tone = "success",
									size = "sm",
								}),
								ui.show(function(): boolean
									return drift_state:get().behind_staging ~= nil
								end, Badge {
									function(): string
										local st = drift_state:get()
										local n = st.behind_staging or 0
										return `{st.staging_ref}: +{n} unshipped`
									end,
									tone = "info",
									size = "sm",
								}),
								ui.show(function(): boolean
									return drift_state:get().behind_dev ~= nil
								end, Badge {
									function(): string
										local st = drift_state:get()
										local n = st.behind_dev or 0
										return `{st.dev_ref}: +{n} unshipped`
									end,
									tone = "neutral",
									size = "sm",
								}),
							},
						},
						ui.show(function(): boolean
							local st = drift_state:get()
							return st.prod_short ~= "" and st.repo == nil
						end, ui.text {
							zeron.t("dialog.no_repo"),
							text_size = "$font.size.sm",
							color = "$text.tertiary",
							wrap = true,
						}),
						ui.show(function(): boolean
							return #commits_computed:get() > 0
						end, ui.column {
							w_full = true,
							gap = "$space.1",
							ui.text {
								zeron.t("dialog.unshipped_heading"),
								text_size = "$font.size.xs",
								weight = "$font.weight.medium",
								color = "$text.secondary",
							},
							ui.scroll {
								w_full = true,
								max_h = 240,
								ui.column {
									w_full = true,
									gap = "$zeron.space.hair",
									ui.each(commits_computed, CommitRow, {
										key = function(c: CommitItem): string
											return c.sha
										end,
									}),
								},
							},
						}, ui.show(function(): boolean
							local st = drift_state:get()
							return st.repo ~= nil and st.behind_dev == 0
						end, ui.text {
							zeron.t("dialog.all_shipped"),
							text_size = "$font.size.sm",
							color = "$zeron.tone.success.ink",
						})),
					}
				end,
			},
		}
	end,
}
