--!nonstrict
-- SSH provider: turn an SSH alias into a connected Tern host.
-- spec = { alias, go? }
--
-- status: ready   if a connected host with that alias exists
--         stopped if a saved (but disconnected) entry exists
--         absent  otherwise
-- ensure: done(c, target?, err?) — c is always a fresh cx
--
-- Target shape (shared by all providers):
--   { id: string, label: string, machine: Machine, hostId: string? }
--   machine.kind == "local"|"ssh" — use target.machine.kind, never target.kind
--   hostId — Tern host UUID (from cx.hosts:add); nil for local targets

local hosts     = require("../../core/hosts")
local jobs      = require("../../core/jobs")
local bootstrap = require("../../remote/bootstrap")

local P = {}
P.kind = "ssh"

local function makeTarget(al, h)
	local m = { id = al, kind = "ssh", alias = al, label = al }
	return { id = al, label = al, machine = m, hostId = h and h.id }
end
P.makeTarget = makeTarget  -- re-exported so arclet.luau can reuse it

function P.status(cx, spec)
	local al = spec and spec.alias
	if not al then return { state = "unknown" } end
	local h = hosts.find(cx, al)
	if h then return { state = "ready", target = makeTarget(al, h) } end
	if hosts.saved(cx, al) then return { state = "stopped" } end
	return { state = "absent" }
end

function P.ensure(cx, spec, job, done)
	local al = spec and spec.alias
	if not al then return done(cx, nil, "ssh provider: alias required") end
	local go = spec.go or false

	-- Already connected — synchronous path; cx is still fresh.
	local h = hosts.find(cx, al)
	if h then
		if go then pcall(function() cx.hosts:switch(h.id) end) end
		done(cx, makeTarget(al, h), nil)
		return
	end

	if hosts.saved(cx, al) then
		-- Saved but not connected: reconnect without full setup.
		bootstrap.connect(cx, al, job, { go = go }, function(c, added, err)
			if err then return done(c, nil, err) end
			done(c, makeTarget(al, added), nil)
		end)
	else
		-- Absent: full tern remote setup.
		bootstrap.run(cx, al, job, { go = go }, function(c, added, err)
			if err then return done(c, nil, err) end
			done(c, makeTarget(al, added), nil)
		end)
	end
end

return P
