--!nonstrict
-- Arclet provider: manage Arclet lifecycle (create/start/stop) and SSH host setup.
-- Owns the SSH alias convention for Arclets.
--
-- P.alias(name)        → "arclet_<name>.ssh"
-- P.nameOfAlias(str)   → arclet name or nil
-- P.status(cx, spec)   → { state, target? }
-- P.start(cx, name, job?, done(c, err?))            arclet resume, no host setup
-- P.stop(cx, name, done(c, err?))                   arclet stop
-- P.create(cx, spec, job, done(c, finalName, err?)) arclet new, no host setup;
--                                                   calls jobs.finish on error
-- P.ensure(cx, spec, job, done(c, target?, err?))   full chain; bootstrap or jobs.finish closes job
-- P.SETUP_STEPS        re-export from bootstrap for section job construction

local common   = require("../../common")
local exec     = require("../../core/exec")
local hosts    = require("../../core/hosts")
local jobs     = require("../../core/jobs")
local machines = require("../../core/machines")
local ssh      = require("../../remote/providers/ssh")
local bootstrap = require("../../remote/bootstrap")

local P = {}
P.kind = "arclet"
P.SETUP_STEPS = bootstrap.SETUP_STEPS

local local_ = machines.localMachine()

-- ── Arclet alias convention (owned here, not in core/hosts) ──────────────────

function P.alias(name)
	return "arclet_" .. name .. ".ssh"
end

function P.nameOfAlias(str)
	return type(str) == "string" and str:match("^arclet_([a-z0-9%-]+)%.ssh$") or nil
end

-- ── Internal helpers ─────────────────────────────────────────────────────────

local function arcletCmd(args, timeout_ms, cb)
	exec.run(local_, { "arclet", "--quiet", table.unpack(args) }, { timeout_ms = timeout_ms }, cb)
end

-- Read arclets-state cache (avoids circular dep with model).
local function readState()
	local cache = require("../../core/cache")
	local v, _ = cache.get("arclets-state", {})
	return type(v) == "table" and v or { arclets = {}, saved = {} }
end

local function findArclet(name)
	for _, a in readState().arclets do
		if a.name == name then return a end
	end
	return nil
end

-- ── Public lifecycle API ──────────────────────────────────────────────────────

-- Resume a STOPPED Arclet (no host setup). Threads fresh cx through.
-- job is optional (used by ensure's ensure chain, nil in toggle).
function P.start(cx, name, job, done)
	arcletCmd({ "resume", name, "--no-connect", "--no-await" }, 600000, function(r, c)
		if not r.ok then
			if job then jobs.finish(c, job, r.why) end
			return done(c, r.why)
		end
		done(c, nil)
	end)
end

-- Stop an Arclet. Threads fresh cx through.
function P.stop(cx, name, done)
	arcletCmd({ "stop", name }, 120000, function(r, c)
		if not r.ok then return done(c, r.why) end
		done(c, nil)
	end)
end

-- Create an Arclet without host setup. Parses JSON output for the final name.
-- On error: calls jobs.finish(c, job, err) then done(c, nil, err).
-- On success: updates job.name/job.title, calls done(c, finalName, nil) — caller does jobs.finish.
function P.create(cx, spec, job, done)
	local name    = spec and spec.name or ""
	local profile = spec and spec.profile
	local args    = { "new" }
	if name ~= "" then table.insert(args, name) end
	for _, v in { "--no-connect", "--no-await", "--json" } do table.insert(args, v) end
	if profile then
		for _, v in common.profile_args(profile) do table.insert(args, v) end
	end
	arcletCmd(args, 900000, function(r, c)
		if not r.ok then
			jobs.finish(c, job, r.why)
			return done(c, nil, r.why)
		end
		local ok, data  = pcall(tern.json.decode, r.stdout)
		local made = ok and type(data) == "table"
			and ((type(data.arclet) == "table" and data.arclet.name) or data.name) or nil
		local final = if type(made) == "string" and made:match(common.NAME) then made else name
		-- Stamp the job with the real name so the view shows it.
		if job and final ~= "" then
			job.name  = final
			job.title = "Create " .. final
		end
		done(c, final, nil)
	end)
end

-- Status (synchronous: uses cx snapshot).
function P.status(cx, spec)
	local name = spec and spec.name
	if not name then return { state = "unknown" } end
	local a = findArclet(name)
	if not a then return { state = "absent" } end
	local h = hosts.find(cx, P.alias(name))
	if h then return { state = "ready" } end
	return { state = "stopped" }
end

-- Full ensure: absent→create+ssh, stopped→start+ssh, active→ssh if not connected.
-- done(c, target?, err?) — c is always the freshest cx.
-- bootstrap (via ssh.ensure) calls jobs.finish unless job.noAutoFinish is set.
function P.ensure(cx, spec, job, done)
	local name = spec and spec.name
	if not name then return done(cx, nil, "arclet provider: name required") end
	local profile = spec.profile
	local go      = spec.go or false
	local al      = P.alias(name)

	-- Synchronous fast-path: already connected.
	local h = hosts.find(cx, al)
	if h then
		if go then pcall(function() cx.hosts:switch(h.id) end) end
		done(cx, ssh.makeTarget(al, h), nil)
		return
	end

	-- afterLive: called with fresh cx once the Arclet is ACTIVE (created or resumed).
	-- Chains to ssh.ensure which handles the host connection and (unless noAutoFinish)
	-- calls jobs.finish.
	local function afterLive(c, err)
		if err then
			jobs.finish(c, job, err)
			return done(c, nil, err)
		end
		job.step = math.max(job.step, 2)
		jobs.redraw()
		ssh.ensure(c, { alias = al, go = go }, job, done)
	end

	local a = findArclet(name)
	if not a then
		-- Create, then connect. P.create threads c through.
		P.create(cx, { name = name, profile = profile }, job, function(c, finalName, err)
			if err then return done(c, nil, err) end  -- jobs.finish already called by create
			-- If the name changed (random), recompute the alias.
			if finalName and finalName ~= "" and finalName ~= name then
				al = P.alias(finalName)
				job.name = finalName
			end
			afterLive(c, nil)
		end)
	elseif a.state == "STOPPED" then
		P.start(cx, name, nil, function(c, err)
			afterLive(c, err)
		end)
	else
		-- ACTIVE but host not connected — no async boundary yet; cx is still valid.
		afterLive(cx, nil)
	end
end

return P
