--!nonstrict
-- Stale-while-revalidate, demand-driven cache.
-- C.define registers a kind; C.get returns the last known value and starts a
-- refresh when stale; C.invalidate forces the next get to refresh.
--
-- run(args, done) contract:
--   done(value, err, offline?)
--   Pass offline=true when the machine is unreachable (e.g. r.unreachable from
--   exec).  This triggers the per-machine backoff without relying on error strings.
--
-- One scheduler timer fires every 1 s and revalidates entries read in the last
-- ~10 s.  Per-machine offline backoff: 5 s → 15 s → 60 s.

local C = {}

local redraw = function() end

local kinds = {}   -- kind -> spec { ttl_ms, key, machine, run }
local entries = {} -- cacheKey -> entry { value, err, at, inflight, args, kind, machineId }
local lastRead = {}

local offline = {}
local BACKOFFS = { 5000, 15000, 60000 }

local function backoffMs(mid)
	local o = offline[mid]
	if not o then return 0 end
	return BACKOFFS[math.min(o.level, #BACKOFFS)] or BACKOFFS[#BACKOFFS]
end

local function markOffline(mid)
	local o = offline[mid] or { level = 0 }
	o.level = math.min(o.level + 1, #BACKOFFS)
	o.failAt = tern.now()
	offline[mid] = o
end

local function markOnline(mid) offline[mid] = nil end

local function isOffline(mid)
	local o = offline[mid]
	if not o then return false end
	return tern.now() - o.failAt < backoffMs(mid)
end

function C.init(opts)
	if opts and opts.redraw then redraw = opts.redraw end
end

function C.define(kind, spec)
	kinds[kind] = spec
end

local function startRefresh(key, entry)
	if entry.inflight then return end
	entry.inflight = true
	local spec = kinds[entry.kind]
	if not spec then entry.inflight = false; return end

	local mid = entry.machineId
	if mid and isOffline(mid) then entry.inflight = false; return end

	spec.run(entry.args, function(value, err, offline_flag)
		entry.inflight = false
		entry.at = tern.now()
		if err then
			-- offline_flag is explicit; never infer from error strings.
			if offline_flag and mid then markOffline(mid) end
			if entry.err ~= err then entry.err = err; redraw() end
			return
		end
		if mid then markOnline(mid) end
		entry.err = nil
		local newJson = tern.json.encode(value or false)
		local oldJson = tern.json.encode(entry.value or false)
		if newJson ~= oldJson then
			entry.value = value
			redraw()
		end
	end)
end

export type Status = { at: number?, stale: boolean, loading: boolean, err: string?, offline: boolean }

function C.get(kind, args): (any?, Status)
	local spec = kinds[kind]
	if not spec then
		return nil, { stale = false, loading = false, err = "unknown kind: " .. tostring(kind), offline = false }
	end
	local key = spec.key(args)
	local now = tern.now()
	lastRead[key] = now

	local entry = entries[key]
	if not entry then
		local m = spec.machine and spec.machine(args)
		entry = { value = nil, err = nil, at = 0, inflight = false, args = args, kind = kind,
			machineId = m and m.id or nil }
		entries[key] = entry
	end

	local stale = entry.at == 0 or (now - entry.at) >= spec.ttl_ms
	local mid = entry.machineId
	local offlineNow = (mid and isOffline(mid)) or false

	if stale and not entry.inflight and not offlineNow then
		startRefresh(key, entry)
	end

	return entry.value, {
		at = if entry.at > 0 then entry.at else nil,
		stale = stale,
		loading = entry.inflight,
		err = entry.err,
		offline = offlineNow,
	}
end

function C.invalidate(kind, match)
	for key, entry in entries do
		if kind == nil or entry.kind == kind then
			if match == nil or match(entry.args) then
				entry.at = 0
			end
		end
	end
end

local ACTIVE_WINDOW_MS = 10000

local function tick()
	local now = tern.now()
	for key, entry in entries do
		local readAt = lastRead[key]
		if readAt and (now - readAt) < ACTIVE_WINDOW_MS then
			local spec = kinds[entry.kind]
			if spec and not entry.inflight then
				local stale = entry.at == 0 or (now - entry.at) >= spec.ttl_ms
				if stale then startRefresh(key, entry) end
			end
		end
	end
	tern.timer(1000, tick)
end
tern.timer(1000, tick)

return C
