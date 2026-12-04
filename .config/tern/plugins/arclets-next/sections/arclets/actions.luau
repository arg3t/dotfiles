--!nonstrict
-- Arclets section action dispatcher.
-- All Arclet lifecycle operations (create/start/stop/ensure) live in
-- remote/providers/arclet.luau. This file only dispatches canvas actions.

local common    = require("../../common")
local hosts     = require("../../core/hosts")
local jobs      = require("../../core/jobs")
local arcletP   = require("../../remote/providers/arclet")
local model     = require("../../sections/arclets/model")

local A = {}

local arcletState  = model.arcletState
local find         = model.find
local refresh      = model.refresh
local redraw       = model.redraw
local later        = model.later

-- ── Setup a saved Arclet as a Tern host ──────────────────────────────────────

local function setup(cx, name, go)
	if jobs.busy[name] then
		return common.notify(cx, "info", "Wait for " .. jobs.busy[name])
	end
	local existing = jobs.get(name)
	if existing and not existing.finished then
		return common.notify(cx, "info", "Wait for " .. existing.title)
	end
	local job = jobs.new(name, "Set up " .. arcletP.alias(name), "Starting the Arclet",
		nil, arcletP.SETUP_STEPS)
	job.name = name
	jobs.busy[name] = "setting up…"
	redraw()
	arcletP.ensure(cx, { name = name, go = go }, job, function(_c, _target, _err)
		-- jobs.finish was called by bootstrap (success) or arcletP internals (error)
	end)
end

-- ── Go to a connected Arclet host ───────────────────────────────────────────

local function go(cx, name)
	local al = arcletP.alias(name)
	local h = hosts.find(cx, al)
	if h then
		hosts.forgetStale(cx, h.id, al)
		cx.hosts:switch(h.id)
	else
		setup(cx, name, true)
	end
end

-- ── Start / stop an Arclet ──────────────────────────────────────────────────

local function toggle(cx, name)
	local a = find(name)
	if not a or jobs.busy[name] then return end
	local starting = a.state == "STOPPED"
	jobs.busy[name] = if starting then "starting…" else "stopping…"
	redraw()
	if starting then
		arcletP.start(cx, name, nil, function(c, err)
			jobs.busy[name] = nil
			if err then
				common.notify(c, "error", "Could not start " .. name, err)
			else
				common.notify(c, "success", "Started " .. name)
				-- If saved as a Tern host but not yet connected, set it up.
				if c and arcletState().saved[name] and not hosts.find(c, arcletP.alias(name)) then
					setup(c, name, false)
				end
			end
			refresh()
		end)
	else
		arcletP.stop(cx, name, function(c, err)
			jobs.busy[name] = nil
			if err then
				common.notify(c, "error", "Could not stop " .. name, err)
			else
				common.notify(c, "success", "Stopped " .. name)
			end
			refresh()
		end)
	end
end

function A.startAll(cx, quiet)
	local n = 0
	for _, a in arcletState().arclets do
		if a.state == "STOPPED" then n += 1; toggle(cx, a.name) end
	end
	if n == 0 and not quiet then common.notify(cx, "info", "No stopped Arclets") end
end

-- ── Shell ───────────────────────────────────────────────────────────────────

local function shell(cx, name)
	local ok, err = pcall(function()
		cx.hosts:terminal("local", { command = "arclet resume " .. name .. '; exec "$SHELL" -l' })
	end)
	if not ok then common.notify(cx, "error", "Could not open a tab", tostring(err)) end
end

-- ── Create a new Arclet from a profile ──────────────────────────────────────

local opSeq = 0

local function create(cx, name, profile)
	local withHost = profile ~= nil and profile.host
	opSeq += 1
	local id = if name ~= "" then name else "new" .. tostring(opSeq)
	local existing = jobs.get(id)
	if existing and not existing.finished then
		return common.notify(cx, "info", "Wait for " .. existing.title)
	end
	local label  = if name ~= "" then name else "a new Arclet"
	local extras = if withHost then arcletP.SETUP_STEPS else nil
	local note   = (if profile then common.describe(profile) .. ". " else "")
		.. "This can take a few minutes."
	local job = jobs.new(id, "Create " .. label, "Creating the Arclet", note, extras)
	if name ~= "" then
		job.name = name
		jobs.busy[name] = "creating…"
	end
	redraw()

	if not withHost then
		-- Create without host setup; jobs.finish on success here.
		arcletP.create(cx, { name = name, profile = profile }, job, function(c, finalName, err)
			if err then return end  -- jobs.finish already called by arcletP.create
			jobs.finish(c, job, nil,
				"Created " .. (if (finalName or "") ~= "" then finalName else "a new Arclet"))
		end)
	else
		-- Create + full host setup; bootstrap calls jobs.finish.
		arcletP.ensure(cx, { name = name, profile = profile, go = false }, job,
			function(_c, _target, _err)
			-- jobs.finish already called by bootstrap or arcletP internals
		end)
	end
end

-- ── New Arclet flow (pick profile → enter name → create) ────────────────────

local function newArclet(cx)
	local profiles, problems = common.load_profiles()
	for _, problem in problems do
		cx:toast("error", problem, "Fix it in " .. tern.plugin.dir .. "/profiles.json")
	end
	local items = {}
	for _, p in profiles do
		table.insert(items, { label = p.name, detail = common.describe(p), current = p.default, profile = p })
	end
	table.insert(items, { label = "arclet defaults", detail = "no profile" })
	cx:pick({ items = items, placeholder = "Profile for the new Arclet", icon = "plus", action = "use" })
		:next(function(item, _, c)
		if not item or not c then return end
		local p = item.profile
		local withHost = p ~= nil and p.host
		c:prompt({ placeholder = if withHost then "Arclet name" else "Arclet name (empty: random)",
			icon = "plus", action = "create" })
			:next(function(name, _, c2)
			if name == nil or not c2 then return end
			if name == "" and withHost then
				return c2:toast("error", "Give the Arclet a name",
					"The profile adds it as a Tern host.")
			end
			if name ~= "" and not name:match(common.NAME) then
				return c2:toast("error", "Bad Arclet name", "Use lowercase letters, digits and -.")
			end
			tern.kv.set("section", "arclets")
			create(c2, name, p)
		end)
	end)
end

-- ── Canvas action dispatcher ─────────────────────────────────────────────────

function A.action(cx, act, value, ev, _ctx)
	if act == "refresh" then
		refresh()
	elseif act == "new" then
		newArclet(cx)
	elseif act == "startall" then
		A.startAll(cx, false)
	elseif act == "dismiss" then
		jobs.drop(value)
	elseif act == "go" or act == "host" or act == "setup" or act == "shell"
		or act == "toggle" or act == "start" or act == "stop" then
		local name = (value ~= nil and value:match(common.NAME) and value)
			or (ev or ""):match("%.ar_([a-z0-9%-]+)")
		if not name or not find(name) then return true end
		if act == "go" then go(cx, name)
		elseif act == "host" or act == "setup" then setup(cx, name, false)
		elseif act == "shell" then shell(cx, name)
		else toggle(cx, name) end
	else
		return false
	end
	redraw()
	return true
end

A.newArclet = newArclet

return A
