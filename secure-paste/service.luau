--!strict
-- Secure Paste background service:
-- Stores secrets atomically in chmod 0600 files under ~/.cache/zeron-secure-paste
-- via python3 stdin (never in CLI argv, env, or Zeron storage), sweeps expired
-- secrets automatically, and exposes metadata-only listing to UI and agents.

local zeron = require("./zeron")("secure-paste")

local PY_VAULT = [=[
import json, os, re, secrets, stat, sys, time

VAULT_DIR = os.path.join(os.path.expanduser("~"), ".cache", "zeron-secure-paste")
INDEX_PATH = os.path.join(VAULT_DIR, "index.json")
MAX_TTL_SECS = 168 * 3600

def ensure_dir():
    os.makedirs(VAULT_DIR, mode=0o700, exist_ok=True)
    st = os.lstat(VAULT_DIR)
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
        raise RuntimeError("vault_dir_unsafe: ~/.cache/zeron-secure-paste must be a real directory")
    os.chmod(VAULT_DIR, 0o700)

def write_atomic_0600(path, data_bytes):
    tmp = f"{path}.tmp.{secrets.token_hex(6)}"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        os.write(fd, data_bytes)
        os.fsync(fd)
    finally:
        os.close(fd)
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)

def shred_file(path):
    try:
        st = os.lstat(path)
        if stat.S_ISREG(st.st_mode):
            size = st.st_size
            if size > 0:
                with open(path, "r+b", buffering=0) as f:
                    f.write(b"\x00" * size)
                    f.flush()
                    os.fsync(f.fileno())
            os.unlink(path)
            return True
    except FileNotFoundError:
        return False
    except OSError:
        try:
            os.unlink(path)
            return True
        except OSError:
            return False
    return False

def load_index():
    try:
        with open(INDEX_PATH, "r", encoding="utf-8") as f:
            data = json.load(f)
            if isinstance(data, list):
                return data
    except (FileNotFoundError, ValueError, OSError):
        pass
    return []

def save_index(items):
    write_atomic_0600(INDEX_PATH, json.dumps(items, separators=(",", ":")).encode("utf-8"))

def safe_id(raw):
    return bool(re.fullmatch(r"sec_[0-9a-f]{12}", raw or ""))

def secret_path(sid):
    return os.path.join(VAULT_DIR, f"{sid}.secret")

def clean_label(raw):
    s = re.sub(r"[^A-Za-z0-9_.\- ]+", "", (raw or "").strip())
    s = re.sub(r"\s+", "_", s)[:48]
    return s or "SECRET"

def mask_value(val):
    v = val.strip()
    if "\n" in v:
        first = v.splitlines()[0].strip()
        if first.startswith("-----BEGIN"):
            return first[:32] + "…"
        v = first
    if len(v) <= 8:
        return "•" * max(4, len(v))
    if len(v) <= 14:
        return v[:2] + "••••" + v[-2:]
    return v[:4] + "••••" + v[-4:]

def sweep_locked():
    ensure_dir()
    now = int(time.time())
    items = load_index()
    kept = []
    removed = 0
    known_files = set()
    for item in items:
        if not isinstance(item, dict):
            continue
        sid = item.get("id", "")
        if not safe_id(sid):
            continue
        path = secret_path(sid)
        exp = int(item.get("expires_at", 0) or 0)
        if exp <= now or not os.path.exists(path):
            if shred_file(path):
                removed += 1
            continue
        item["path"] = path
        kept.append(item)
        known_files.add(f"{sid}.secret")
    # Clean orphaned .secret files older than MAX_TTL_SECS or untracked
    try:
        for name in os.listdir(VAULT_DIR):
            if not name.endswith(".secret") or name in known_files:
                continue
            p = os.path.join(VAULT_DIR, name)
            try:
                age = now - int(os.lstat(p).st_mtime)
                if age > MAX_TTL_SECS:
                    if shred_file(p):
                        removed += 1
            except OSError:
                pass
    except OSError:
        pass
    kept.sort(key=lambda x: int(x.get("created_at", 0)), reverse=True)
    save_index(kept)
    return kept, removed

op = sys.argv[1] if len(sys.argv) > 1 else "list"

if op == "store":
    label = clean_label(sys.argv[2] if len(sys.argv) > 2 else "")
    ttl_hours = max(1, min(168, int(sys.argv[3] if len(sys.argv) > 3 else "24")))
    val = sys.stdin.read()
    if not val or not val.strip():
        raise RuntimeError("empty_secret: Secret value is empty")
    kept, _ = sweep_locked()
    now = int(time.time())
    sid = "sec_" + secrets.token_hex(6)
    path = secret_path(sid)
    # Write raw value (single trailing newline stripped only if non-PEM? Preserve exact value as pasted)
    write_atomic_0600(path, val.encode("utf-8"))
    entry = {
        "id": sid,
        "label": label,
        "hint": mask_value(val),
        "path": path,
        "created_at": now,
        "expires_at": now + ttl_hours * 3600,
        "ttl_hours": ttl_hours,
    }
    kept.insert(0, entry)
    save_index(kept)
    print(json.dumps({"entry": entry, "secrets": kept}))

elif op == "list":
    kept, removed = sweep_locked()
    print(json.dumps({"secrets": kept, "removed": removed}))

elif op == "shred":
    sid = sys.argv[2] if len(sys.argv) > 2 else ""
    if not safe_id(sid):
        raise RuntimeError("bad_id: Invalid secret id")
    kept, _ = sweep_locked()
    shred_file(secret_path(sid))
    kept = [x for x in kept if x.get("id") != sid]
    save_index(kept)
    print(json.dumps({"ok": True, "secrets": kept}))

elif op == "shred_all":
    kept, _ = sweep_locked()
    count = 0
    for item in kept:
        if shred_file(secret_path(item["id"])):
            count += 1
    try:
        for name in os.listdir(VAULT_DIR):
            if name.endswith(".secret"):
                if shred_file(os.path.join(VAULT_DIR, name)):
                    count += 1
    except OSError:
        pass
    save_index([])
    print(json.dumps({"count": count, "secrets": []}))

else:
    raise RuntimeError(f"unknown_op: {op}")
]=]

local function run_vault(op: string, extra_args: { string }?, stdin_text: string?): any
	local args = { "-c", PY_VAULT, op }
	if extra_args then
		for _, a in extra_args do
			table.insert(args, a)
		end
	end
	local r = zeron.run("python3", args, { stdin = stdin_text, timeout = 15 }):await()
	if r.status ~= 0 then
		local msg = if r.stderr ~= "" then r.stderr else r.stdout
		msg = string.gsub(msg, "^%s+", "")
		msg = string.gsub(msg, "%s+$", "")
		error(if msg ~= "" then msg else `python3 failed ({r.status})`, 0)
	end
	return zeron.json.decode(r.stdout)
end

zeron.serve("store", function(args: any)
	local a = args or {}
	local value = if type(a.value) == "string" then a.value else ""
	if value == "" then
		error("empty_secret: Secret value is empty", 0)
	end
	local label = if type(a.label) == "string" then a.label else "SECRET"
	local ttl = if type(a.ttl_hours) == "number" then math.clamp(math.floor(a.ttl_hours), 1, 168) else 24
	local res = run_vault("store", { label, tostring(ttl) }, value)
	zeron.emit("changed", { secrets = res.secrets })
	return res
end)

zeron.serve("list", function()
	return run_vault("list", nil, nil)
end, { safe = true })

zeron.serve("shred", function(args: any)
	local id = if type(args) == "table" and type(args.id) == "string" then args.id else ""
	local res = run_vault("shred", { id }, nil)
	zeron.emit("changed", { secrets = res.secrets })
	return res
end)

zeron.serve("shred_all", function()
	local res = run_vault("shred_all", nil, nil)
	zeron.emit("changed", { secrets = res.secrets })
	return res
end)

zeron.serve("sweep", function()
	local res = run_vault("list", nil, nil)
	if res.removed and res.removed > 0 then
		zeron.emit("changed", { secrets = res.secrets })
	end
	return res
end, { safe = true })

type PendingRequest = {
	req_id: string,
	label: string,
	reason: string,
	ttl_hours: number,
	chat: string?,
	created_at: number,
	done: boolean,
	cancelled: boolean,
	entry: any?,
}

local pending_requests: { [string]: PendingRequest } = {}
local req_seq = 0

local function list_pending_public(): { any }
	local out: { any } = {}
	for _, req in pending_requests do
		if not req.done then
			table.insert(out, {
				req_id = req.req_id,
				label = req.label,
				reason = req.reason,
				ttl_hours = req.ttl_hours,
				chat = req.chat,
				created_at = req.created_at,
			})
		end
	end
	table.sort(out, function(a: any, b: any): boolean
		return (a.created_at or 0) < (b.created_at or 0)
	end)
	return out
end

zeron.serve("pending_requests", function()
	return { requests = list_pending_public() }
end, { safe = true })

zeron.serve("resolve_request", function(args: any)
	local a = args or {}
	local req_id = if type(a.req_id) == "string" then a.req_id else ""
	local req = pending_requests[req_id]
	if not req then
		return { ok = false, reason = "not_found" }
	end
	req.done = true
	req.cancelled = a.cancelled == true
	req.entry = a.entry
	zeron.emit("requests_changed", { requests = list_pending_public() })
	return { ok = true }
end)

zeron.tool {
	name = "request_secret",
	run = function(args: any, call: any)
		local a = args or {}
		local label = if type(a.label) == "string" and a.label ~= "" then a.label else "SECRET"
		local reason = if type(a.reason) == "string" then a.reason else ""
		local ttl = if type(a.ttl_hours) == "number" then math.clamp(math.floor(a.ttl_hours), 1, 168) else 24
		req_seq += 1
		local req_id = `req_{os.time()}_{req_seq}`
		local chat = if type(call) == "table" and type(call.chat) == "string" then call.chat else nil
		local req: PendingRequest = {
			req_id = req_id,
			label = label,
			reason = reason,
			ttl_hours = ttl,
			chat = chat,
			created_at = os.time(),
			done = false,
			cancelled = false,
			entry = nil,
		}
		pending_requests[req_id] = req

		zeron.emit("request_secret", {
			req_id = req.req_id,
			label = req.label,
			reason = req.reason,
			ttl_hours = req.ttl_hours,
			chat = req.chat,
			created_at = req.created_at,
		})
		zeron.emit("requests_changed", { requests = list_pending_public() })

		pcall(function()
			zeron.notify {
				title = `Secret requested: {label}`,
				body = if reason ~= "" then reason else "Paste privately in Secure Paste (stored in a chmod 0600 file).",
				session = chat,
			}
		end)

		local deadline = os.time() + 300
		while not req.done and os.time() < deadline do
			zeron.sleep(0.25):await()
		end
		pending_requests[req_id] = nil
		zeron.emit("requests_changed", { requests = list_pending_public() })

		if not req.done then
			return { status = "timed_out", label = label }
		end
		if req.cancelled or type(req.entry) ~= "table" then
			return { status = "cancelled", label = label }
		end
		return {
			status = "provided",
			id = req.entry.id,
			label = req.entry.label,
			path = req.entry.path,
			hint = req.entry.hint,
			expires_at = req.entry.expires_at,
			ttl_hours = req.entry.ttl_hours,
			usage_note = "Read this secret directly from its chmod 0600 file path in shell or code. Never echo the raw secret into chat.",
		}
	end,
}

zeron.tool {
	name = "list_vaulted_secrets",
	run = function()
		local res = run_vault("list", nil, nil)
		return {
			secrets = res.secrets,
			usage_note = "Read any secret directly from its chmod 0600 file path in shell or code (e.g. $(cat <path>)). Never echo raw secret values into chat replies.",
		}
	end,
}

-- Sweep expired secret files every 10 minutes.
zeron.every(600, function()
	local ok, res = pcall(function()
		return run_vault("list", nil, nil)
	end)
	if ok and res and res.removed and res.removed > 0 then
		zeron.emit("changed", { secrets = res.secrets })
	end
end)
