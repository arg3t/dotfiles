--!nonstrict
-- Section registry, Ctx builder, and canvas_action router.
-- RT.register(section)    -- add a Section (order matters: workspaces, arclets, jj)
-- RT.sections()           -- ordered list
-- RT.currentSection()     -- active section id (from kv)
-- RT.buildCtx(cx, own)    -- builds Ctx for the current session
-- RT.dispatch(ev, cx, followAndDraw, report) -- routes one canvas_action event
-- RT.sectionBar(currentId) -- renders the "Workspaces | Arclets | …" bar

local machines = require("../core/machines")
local cache = require("../core/cache")

local RT = {}

local PLUGIN = tern.plugin.id
local TITLES = { "Arclets", "jj diff" }  -- canvas titles this plugin owns

local registry = {}   -- ordered Section objects
local byId = {}

function RT.register(s)
	table.insert(registry, s)
	byId[s.id] = s
end

function RT.sections() return registry end

function RT.currentSection()
	local id = tern.kv.get("section")
	for _, s in registry do if s.id == id then return id end end
	return registry[1] and registry[1].id or "workspaces"
end

function RT.setSection(id)
	tern.kv.set("section", id)
end

-- Builds the Ctx for the shown session.
function RT.buildCtx(cx, own)
	local session = cx.sessions:current()
	local hostId = nil
	for _, s in cx.sessions:list() do
		if s.id == session.id then hostId = s.host; break end
	end
	local m = if hostId then (machines.ofHost(cx, hostId) or machines.localMachine()) else machines.localMachine()
	local folder = machines.sessionFolder(cx, session.id)
	local probe = nil
	if folder and m then
		local args = { machine = m, folder = folder, machineId = m.id }
		probe, _ = cache.get("vcs-probe", args)
	end
	-- firstContent is from rail; injected via RT.setFirstContent.
	local content = RT._firstContent and RT._firstContent(cx)
	return { session = session, machine = m, folder = folder, probe = probe, content = content }
end

-- Injected by window.luau after rail is wired up.
RT._firstContent = nil

-- Section bar UI node (pure; called by draw.luau).
function RT.sectionBar(currentId)
	local ui = tern.ui
	local buttons = {}
	for _, s in registry do
		table.insert(buttons, ui.node("row", {
			key = s.id, title = s.title, aria = s.title, grow = 1,
			role = if currentId == s.id then "arc.viewOn" else "arc.view",
			actions = { click = "asec=" .. s.id },
		}, {
			ui.node("icon", { key = "ic", name = s.icon }),
		}))
	end
	return ui.node("row", { key = "sections", role = "arc.views" }, buttons)
end

-- Routes one canvas_action event; returns true if handled.
function RT.dispatch(ev, cx, followAndDraw, report)
	if ev.owner and ev.owner ~= PLUGIN then return false end
	local titleOk = not ev.title
	for _, t in ipairs(TITLES) do if ev.title == t then titleOk = true end end
	if not titleOk then return false end

	local act, value = ev.act, ev.value
	if value == nil then act, value = string.match(ev.act or "", "^([^=]+)=?(.*)$") end

	-- Section switch (no prefix; any section can emit it).
	if act == "asec" then
		local sectionId = value
		if byId[sectionId] then
			RT.setSection(sectionId)
			local own = {}  -- ours() is in rail; sections don't need it for activate
			local ctx = RT.buildCtx(cx, own)
			local s = byId[sectionId]
			if s.activate then pcall(s.activate, cx, ctx) end
		end
		followAndDraw(cx)
		return true
	end

	-- Prefixed acts: "sectionid:act=value".
	for _, s in registry do
		local prefix = s.id .. ":"
		if act:sub(1, #prefix) == prefix then
			local shortAct = act:sub(#prefix + 1)
			local ctx = RT.buildCtx(cx, {})
			local ok, handled = pcall(s.action, cx, shortAct, value, ev, ctx)
			if not ok then report(cx, handled); return true end
			if handled then followAndDraw(cx); return true end
			return false
		end
	end

	-- Unprefixed fallback: try active section first, then others.
	local activeId = RT.currentSection()
	local ordered = {}
	for _, s in registry do
		if s.id == activeId then table.insert(ordered, 1, s) else table.insert(ordered, s) end
	end
	for _, s in ordered do
		local ctx = RT.buildCtx(cx, {})
		local ok, handled = pcall(s.action, cx, act, value, ev, ctx)
		if not ok then report(cx, handled); return true end
		if handled then followAndDraw(cx); return true end
	end
	return false
end

return RT
