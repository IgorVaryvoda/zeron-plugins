--!strict
-- Release Drift background service:
-- Fetches live production release-manifest JSON and computes read-only git
-- commit drift against origin/main, origin/staging, and origin/dev.

local zeron = require("./zeron")("release-drift")

local GIT_ENV = { LC_ALL = "C", GIT_TERMINAL_PROMPT = "0", GIT_OPTIONAL_LOCKS = "0" }
local GIT_BASE = { "-c", "core.quotepath=off", "-c", "color.ui=false", "-c", "core.pager=cat", "-c", "core.fsmonitor=false" }

local function run_git(cwd: string, args: { string }): { status: number, stdout: string, stderr: string }
	local all = table.clone(GIT_BASE)
	table.insert(all, 1, cwd)
	table.insert(all, 1, "-C")
	for _, a in args do
		table.insert(all, a)
	end
	return zeron.run("git", all, { timeout = 15, env = GIT_ENV }):await()
end

local function trim(s: string): string
	return (string.gsub(string.gsub(s, "^%s+", ""), "%s+$", ""))
end

local function extract_sha(doc: any): string?
	if type(doc) ~= "table" then
		return nil
	end
	for _, k in { "buildId", "sha", "commit", "gitSha", "git_sha", "revision" } do
		local v = doc[k]
		if type(v) == "string" and string.match(v, "^[0-9a-fA-F]+$") and #v >= 7 then
			return v
		end
	end
	return nil
end

local function find_repo_for_sha(configured: string?, sha: string): string?
	local commit_spec = sha .. "^{commit}"
	if type(configured) == "string" and configured ~= "" then
		local r = run_git(configured, { "cat-file", "-e", commit_spec })
		if r.status == 0 then
			return configured
		end
		-- Even if sha isn't fetched yet, honor explicit configured repo if it's a valid git repo
		local g = run_git(configured, { "rev-parse", "--git-dir" })
		if g.status == 0 then
			return configured
		end
	end

	local ok, folders = pcall(function()
		return zeron.folders():await()
	end)
	if not ok or type(folders) ~= "table" then
		return nil
	end
	local seen: { [string]: boolean } = {}
	for _, folder in folders do
		if type(folder) == "string" and folder ~= "" and not seen[folder] then
			seen[folder] = true
			local r = run_git(folder, { "cat-file", "-e", commit_spec })
			if r.status == 0 then
				return folder
			end
		end
	end
	return nil
end

local function count_ahead(cwd: string, base_sha: string, target_ref: string): number?
	if target_ref == "" then
		return nil
	end
	local r = run_git(cwd, { "rev-list", "--count", `{base_sha}..{target_ref}` })
	if r.status ~= 0 then
		return nil
	end
	return tonumber(trim(r.stdout))
end

local function recent_commits(cwd: string, base_sha: string, target_ref: string, limit: number): { { sha: string, subject: string } }
	local out: { { sha: string, subject: string } } = {}
	if target_ref == "" then
		return out
	end
	local r = run_git(cwd, { "log", "--no-merges", `-n`, tostring(limit), "--format=%h\t%s", `{base_sha}..{target_ref}` })
	if r.status ~= 0 or r.stdout == "" then
		return out
	end
	for line in string.gmatch(r.stdout .. "\n", "([^\n]*)\n") do
		local tab = string.find(line, "\t", 1, true)
		if tab then
			local h = string.sub(line, 1, tab - 1)
			local subj = string.sub(line, tab + 1)
			if h ~= "" then
				table.insert(out, { sha = h, subject = subj })
			end
		end
	end
	return out
end

zeron.serve("check", function(args: any)
	local a = if type(args) == "table" then args else {}
	local url = if type(a.manifest_url) == "string" and a.manifest_url ~= ""
		then a.manifest_url
		else "https://www.sirv.studio/api/release-manifest"
	local main_ref = if type(a.main_ref) == "string" and a.main_ref ~= "" then a.main_ref else "origin/main"
	local staging_ref = if type(a.staging_ref) == "string" and a.staging_ref ~= "" then a.staging_ref else "origin/staging"
	local dev_ref = if type(a.dev_ref) == "string" and a.dev_ref ~= "" then a.dev_ref else "origin/dev"

	local resp = zeron.fetch(url, { method = "GET", timeout = 15 }):await()
	if resp.status < 200 or resp.status >= 300 then
		error(`manifest_http_{resp.status}: Manifest URL returned HTTP {resp.status}`, 0)
	end
	local ok_json, doc = pcall(zeron.json.decode, resp.body)
	if not ok_json or type(doc) ~= "table" then
		error("manifest_invalid_json: Manifest URL did not return valid JSON", 0)
	end

	local prod_sha = extract_sha(doc)
	if not prod_sha then
		error("manifest_no_sha: Manifest JSON did not include buildId/sha/commit", 0)
	end
	local version_label = if type(doc.productVersionLabel) == "string" and doc.productVersionLabel ~= ""
		then doc.productVersionLabel
		elseif type(doc.version) == "string" then doc.version
		elseif type(doc.productVersion) == "string" then `v{doc.productVersion}`
		else ""

	local repo = find_repo_for_sha(a.repo_path, prod_sha)
	local behind_main: number? = nil
	local behind_staging: number? = nil
	local behind_dev: number? = nil
	local commits: { { sha: string, subject: string } } = {}

	if repo then
		behind_main = count_ahead(repo, prod_sha, main_ref)
		behind_staging = count_ahead(repo, prod_sha, staging_ref)
		behind_dev = count_ahead(repo, prod_sha, dev_ref)
		if behind_dev and behind_dev > 0 then
			commits = recent_commits(repo, prod_sha, dev_ref, 15)
		end
	end

	local result = {
		checked_at = os.time(),
		manifest_url = url,
		prod_sha = prod_sha,
		prod_short = string.sub(prod_sha, 1, 10),
		version_label = version_label,
		repo = repo,
		main_ref = main_ref,
		staging_ref = staging_ref,
		dev_ref = dev_ref,
		behind_main = behind_main,
		behind_staging = behind_staging,
		behind_dev = behind_dev,
		commits = commits,
	}
	zeron.emit("updated", result)
	return result
end, { safe = true })
