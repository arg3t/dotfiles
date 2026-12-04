--!nonstrict
-- Arclets section state: cache, model computation, and lifecycle helpers.
local common   = require("../../common")
local exec     = require("../../core/exec")
local machines = require("../../core/machines")
local cache    = require("../../core/cache")
local hosts    = require("../../core/hosts")
local jobs     = require("../../core/jobs")
local arcletP  = require("../../remote/providers/arclet")

local M = {}
local local_ = machines.localMachine()

-- Alias convention lives in the arclet provider; re-export for section convenience.
M.alias       = arcletP.alias
M.nameOfAlias = arcletP.nameOfAlias

local AUTOSTART = true
local AUTOSTART_GAP_S = 600

local hooks = { redraw = function() end, later = function(ms, fn) tern.timer(ms, fn) end }

-- Runs `arclet --quiet <args>` on this Mac.
local function arcletCmd(args: { string }, timeout_ms: number, cb: (exec.Result, any?) -> ())
	local argv = { "arclet", "--quiet", table.unpack(args) }
	exec.run(local_, argv, { timeout_ms = timeout_ms }, cb)
end

cache.define("arclets-state", {
	ttl_ms = 60000,
	key = function(_) return "arclets" end,
	machine = function(_) return local_ end,
	run = function(_, done)
		local arclets, saved, listErr
		local pending = 2
		local function finish()
			pending -= 1
			if pending == 0 then
				done({ arclets = arclets or {}, saved = saved or {}, err = listErr, at = os.time() }, nil)
			end
		end
		arcletCmd({ "list", "--json" }, 60000, function(r)
			local list, e = common.parse_list(r)
			listErr = e
			if list then
				table.sort(list, function(a, b) return a.name < b.name end)
				arclets = list
			end
			finish()
		end)
		exec.run(local_, { "tern", "remote", "hosts" }, { timeout_ms = 10000 }, function(r)
			local s = {}
			for name in r.stdout:gmatch("\tarclet_([a-z0-9%-]+)%.ssh") do s[name] = true end
			saved = s
			finish()
		end)
	end,
})

local function arcletState()
	local v, _ = cache.get("arclets-state", {})
	if type(v) == "table" then return v end
	return { arclets = {}, saved = {}, err = nil, at = nil }
end

local function refresh()
	cache.invalidate("arclets-state")
end

local function find(name)
	for _, a in arcletState().arclets do
		if a.name == name then return a end
	end
	return nil
end

-- Plain data for the view (JSON-encodable).
function M.model(cx, _ctx)
	local st, status = cache.get("arclets-state", {})
	if type(st) ~= "table" then st = { arclets = {}, saved = {}, err = nil, at = nil } end
	local loading = status.loading
	local connected = {}
	for _, h in cx.hosts:list() do
		local n = h.kind == "remote" and h.state == "connected" and arcletP.nameOfAlias(h.name)
		if n then connected[n] = true end
	end
	local rows = {}
	for _, a in st.arclets do
		table.insert(rows, {
			name = a.name, state = a.state, region = a.region, branch = a.branch,
			busy = jobs.busy[a.name], saved = st.saved[a.name] == true, connected = connected[a.name] == true,
		})
	end
	return {
		arclets = rows, ops = jobs.list(), err = st.err, loading = loading,
		at = if st.at then os.date("%H:%M:%S", st.at) else nil,
	}
end

function M.section()
	return if tern.kv.get("section") == "arclets" then "arclets" else "workspaces"
end

function M.setSection(section)
	tern.kv.set("section", section)
	if section == "arclets" then refresh() end
end

local named = {}
function M.nameSessions(cx)
	local hostMap = {}
	for _, h in cx.hosts:list() do
		local n = h.kind == "remote" and h.state == "connected" and not named[h.id]
			and arcletP.nameOfAlias(h.name)
		if n then hostMap[h.id] = n end
	end
	if next(hostMap) == nil then return end
	for _, s in cx.sessions:list() do
		local n = hostMap[s.host]
		if n then
			named[s.host] = true
			if s.name == "Default" then
				local ok, err = pcall(cx.sessions.rename, cx.sessions, s.id, n)
				if not ok then tern.log.warn("arclets: cannot rename session", n, err) end
			end
		end
	end
end

function M.autostart(cx)
	if not AUTOSTART then return end
	local now = os.time()
	local last = tern.kv.get("autostart_at")
	if type(last) == "number" and now - last < AUTOSTART_GAP_S then return end
	tern.kv.set("autostart_at", now)
	cache.invalidate("arclets-state")
	tern.timer(3000, function(c)
		if not c then return end
		local st = arcletState()
		if #st.arclets > 0 or st.err then
			local actions = require("../../sections/arclets/actions")
			actions.startAll(c, true)
		end
	end)
end

function M.init(h)
	hooks = h
	jobs.init({ redraw = h.redraw, later = h.later, refresh = refresh })
	cache.get("arclets-state", {})
end

-- Exports for actions.luau.
M.arcletState = arcletState
M.find        = find
M.refresh     = refresh
M.redraw      = function() hooks.redraw() end
M.later       = function(ms, fn) hooks.later(ms, fn) end

return M
