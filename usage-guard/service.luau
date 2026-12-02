--!strict
-- Usage Guard background service:
-- Watches usage.threshold, limit.hit, login.expired, and account.signed_out
-- for active, non-hidden providers only.

local zeron = require("./zeron")("usage-guard")

local auto_rotate_store = zeron.store("auto_rotate", false)
local notify_auth_store = zeron.store("notify_auth", true)
local warn_below_store = zeron.store("warn_below", 15)
local hidden_store = zeron.store("hidden_providers", {} :: { [string]: boolean })
local only_store = zeron.store("only_providers", "")

local function is_provider_allowed(provider: string): boolean
	local p = string.lower(provider)
	local hidden = hidden_store:get()
	if type(hidden) == "table" and hidden[p] == true then
		return false
	end
	local only = only_store:get()
	if type(only) == "string" and only ~= "" then
		for part in string.gmatch(only .. ",", "([^,]+),") do
			local item = string.lower((string.gsub(string.gsub(part, "^%s+", ""), "%s+$", "")))
			if item ~= "" and item == p then
				return true
			end
		end
		return false
	end
	return true
end

zeron.serve("sync_prefs", function(args: any)
	if type(args) == "table" then
		if type(args.auto_rotate) == "boolean" then
			auto_rotate_store:set(args.auto_rotate)
		end
		if type(args.notify_auth) == "boolean" then
			notify_auth_store:set(args.notify_auth)
		end
		if type(args.warn_below) == "number" then
			warn_below_store:set(math.clamp(math.floor(args.warn_below), 5, 50))
		end
		if type(args.hidden_providers) == "table" then
			hidden_store:set(args.hidden_providers)
		end
		if type(args.only_providers) == "string" then
			only_store:set(args.only_providers)
		end
	end
	return { ok = true }
end)

local function min_remaining(usage_row: any): number
	if type(usage_row) ~= "table" or type(usage_row.windows) ~= "table" or #usage_row.windows == 0 then
		return 100
	end
	local low = 100
	for _, w in usage_row.windows do
		if type(w) == "table" and type(w.remaining) == "number" and w.remaining < low then
			low = w.remaining
		end
	end
	return low
end

local function try_rotate(provider: string, reason: string)
	if auto_rotate_store:get() ~= true or not is_provider_allowed(provider) then
		return
	end
	local ok_acc, accs = pcall(function()
		return zeron.accounts({ provider = provider }):await()
	end)
	if not ok_acc or type(accs) ~= "table" then
		return
	end
	local ok_u, usages = pcall(function()
		return zeron.usage({ provider = provider }):await()
	end)
	local rem_by_acc: { [string]: number } = {}
	if ok_u and type(usages) == "table" then
		for _, u in usages do
			if type(u) == "table" and type(u.account) == "string" then
				rem_by_acc[u.account] = min_remaining(u)
			end
		end
	end

	local best_acc: string? = nil
	local best_rem = -1
	for _, a in accs do
		if type(a) == "table" and not a.active and a.switchable and not a.signed_out and type(a.account) == "string" then
			local rem = rem_by_acc[a.account] or 100
			if rem > best_rem then
				best_rem = rem
				best_acc = a.account
			end
		end
	end

	if best_acc then
		local ok_sw, res = pcall(function()
			return zeron.switch_account({ provider = provider, account = best_acc :: string, when_idle = true }):await()
		end)
		if ok_sw then
			local status = if type(res) == "table" then tostring(res.status or "switched") else "switched"
			zeron.emit("rotated", { provider = provider, account = best_acc, status = status, reason = reason })
			pcall(function()
				zeron.notify {
					title = `Usage Guard rotated {provider}`,
					body = `Switching to {best_acc} ({status}; triggered by {reason}).`,
				}
			end)
		end
	end
end

zeron.on("usage.threshold", function(e: any)
	if type(e) ~= "table" or type(e.provider) ~= "string" or not is_provider_allowed(e.provider) then
		return
	end
	local thresh = warn_below_store:get()
	if type(e.remaining) == "number" and type(thresh) == "number" and e.remaining > thresh then
		return
	end
	if notify_auth_store:get() ~= false then
		pcall(function()
			zeron.notify {
				title = `{e.provider} quota low ({math.floor(e.remaining or 0)}% left)`,
				body = `Window "{e.window or "usage"}" dropped below {thresh}%.`,
			}
		end)
	end
	try_rotate(e.provider, "low quota")
end, { below = 20 })

zeron.on("limit.hit", function(e: any)
	if type(e) ~= "table" or type(e.provider) ~= "string" or not is_provider_allowed(e.provider) then
		return
	end
	if notify_auth_store:get() ~= false then
		pcall(function()
			zeron.notify {
				title = `{e.provider} hit usage limit`,
				body = if e.blocked_turn then "A running turn was stopped by the provider limit." else `Window "{e.window or "limit"}" reached 100%.`,
				session = e.chat,
			}
		end)
	end
	try_rotate(e.provider, "limit hit")
end)

zeron.on("login.expired", function(e: any)
	if type(e) ~= "table" or type(e.provider) ~= "string" or not is_provider_allowed(e.provider) then
		return
	end
	if notify_auth_store:get() ~= false then
		pcall(function()
			zeron.notify {
				title = `{e.provider} login expired`,
				body = `Re-authenticate {e.account or "your account"} in Settings -> Providers to avoid fallback.`,
				session = e.chat,
			}
		end)
	end
end)

zeron.on("account.signed_out", function(e: any)
	if type(e) ~= "table" or type(e.provider) ~= "string" or not is_provider_allowed(e.provider) then
		return
	end
	if notify_auth_store:get() ~= false then
		pcall(function()
			zeron.notify {
				title = `{e.provider} signed out`,
				body = `Account {e.account or ""} signed out.`,
				session = e.chat,
			}
		end)
	end
end)
