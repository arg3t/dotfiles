--!nonstrict
-- Thin coordinator: wires shell/ and sections/ together.
-- All placement logic is in shell/rail.luau, draw loop in shell/draw.luau,
-- action dispatch in shell/router.luau.
local rail    = require("./shell/rail")
local draw    = require("./shell/draw")
local router  = require("./shell/router")
local cache   = require("./core/cache")
local tickets = require("./services/tickets")

-- Load each section's dependencies directly (init.luau is a build() factory with no
-- top-level requires; modules are passed in so the fixture harness can resolve paths).
local wsModel   = require("./sections/workspaces/model")
local wsView    = require("./sections/workspaces/view")
local wsActions = require("./sections/workspaces/actions")
local wsSect    = (require("./sections/workspaces/init")).build(wsModel, wsView, wsActions)

local arcModel   = require("./sections/arclets/model")
local arcView    = require("./sections/arclets/view")
local arcActions = require("./sections/arclets/actions")
local arcSect    = (require("./sections/arclets/init")).build(arcModel, arcView, arcActions)

local jjModel   = require("./sections/jj/model")
local jjView    = require("./sections/jj/view")
local jjActions = require("./sections/jj/actions")
local jjSvc     = require("./services/jj")
local jjSect    = (require("./sections/jj/init")).build(jjModel, jjView, jjActions, jjSvc)

local tktModel   = require("./sections/tickets/model")
local tktView    = require("./sections/tickets/view")
local tktActions = require("./sections/tickets/actions")
local tktSect    = (require("./sections/tickets/init")).build(tktModel, tktView, tktActions, tickets)

local ghModel   = require("./sections/github/model")
local ghView    = require("./sections/github/view")
local ghActions = require("./sections/github/actions")
local ghSvc     = require("./services/github")
local ghSect    = (require("./sections/github/init")).build(ghModel, ghView, ghActions, ghSvc)

local PLUGIN = tern.plugin.id

-- ---- Error reporting -------------------------------------------------------

local problem = nil
local function report(cx, text)
	problem = tostring(text)
	tern.log.warn(PLUGIN .. ": " .. problem)
	pcall(function() cx:toast("error", tern.plugin.name, if #problem <= 80 then problem else "See Tern's log for details.") end)
end

rail.setReport(report)

-- ---- followAndDraw ---------------------------------------------------------

local function followAndDraw(cx)
	local ok, err = pcall(rail.follow, cx)
	if not ok and problem ~= tostring(err) then report(cx, err) end
	-- Direct draw: responds immediately even if the timer hook is paused after a
	-- budget overrun.  Queued draw still runs for subsequent changes.
	pcall(draw.draw, cx)
	draw.redraw()
end

-- ---- Wiring ----------------------------------------------------------------

-- Register sections (order = section bar order).
router.register(wsSect)
router.register(arcSect)
router.register(jjSect)
router.register(tktSect)
router.register(ghSect)

-- Inject firstContent callback into router for Ctx.
router._firstContent = function(cx)
	local own, byTab = rail.ours(cx)
	local tab = rail.shownTab(cx)
	return tab and rail.firstContent(cx, tab, own) or nil
end

-- Wire the cache redraw callback before any section init or model load.
cache.init({ redraw = draw.redraw })

-- Init sections (hooks: redraw, report, ours; redraw is draw.redraw).
wsSect.init({
	redraw = draw.redraw,
	report = report,
	ours = function(cx) return (rail.ours(cx)) end,
})
arcSect.init({
	redraw = draw.redraw,
	later = function(ms, fn) tern.timer(ms, fn) end,
})

-- Init draw with all deps.
draw.init(rail, router, wsSect, arcSect)

-- ---- canvas_action routing -------------------------------------------------

local function returnFocus(cx, pane)
	local own = rail.ours(cx)
	if not own[cx.session:focused() or -1] then return end
	local tab = pane and cx.session:tab_of(pane)
	local target = tab and rail.firstContent(cx, tab, own)
	if target then cx.layout:focus(target) end
end

tern.on("canvas_action", function(ev, cx)
	returnFocus(cx, ev.pane)
	tern.timer(0, function(c) if c then pcall(returnFocus, c, ev.pane) end end)
	local ok, result = pcall(router.dispatch, ev, cx, followAndDraw, report)
	if not ok then
		tern.log.warn("arclets router: " .. tostring(result))
		report(cx, tostring(result))
		return false
	end
	return result
end)

-- ---- Commands --------------------------------------------------------------

tern.command({ id = "toggle", title = "Show or hide the sidebar", icon = "sidebar", keys = { "cmd+\\" },
	run = function(cx)
		local own = rail.ours(cx)
		if rail.wantPanel and next(own) ~= nil then
			rail.setWantPanel(false)
			for pane in own do cx.layout:close(pane); rail.clearRendered(pane) end
			return
		end
		rail.setWantPanel(true)
		followAndDraw(cx)
	end })

for i = 1, 9 do
	tern.command({ id = "goto_" .. i, title = "Sidebar: go to session " .. i, icon = "sidebar", keys = { "cmd+ctrl+" .. i },
		run = function(cx) wsSect.gotoIndex(cx, i); followAndDraw(cx) end })
end
tern.command({ id = "attention", title = "Sidebar: next pane that needs you", icon = "bell", keys = { "cmd+ctrl+0" },
	run = function(cx) wsSect.attention(cx); followAndDraw(cx) end })
tern.command({ id = "filter", title = "Sidebar: filter sessions", icon = "search", keys = { "cmd+ctrl+f" },
	run = function(cx)
		router.setSection("workspaces")
		-- Dispatch filter action through the section.
		local ev = { act = "workspaces:filter", node = nil, owner = PLUGIN, title = "Arclets" }
		router.dispatch(ev, cx, followAndDraw, report)
	end })
tern.command({ id = "arclets", title = "Arclets", icon = "server", keys = { "ctrl+cmd+a" },
	run = function(cx)
		router.setSection("arclets")
		rail.setWantPanel(true)
		followAndDraw(cx)
	end })
tern.command({ id = "new_arclet", title = "Arclet: New…", icon = "plus",
	run = function(cx) arcSect.newArclet(cx) end })
tern.command({ id = "start_all", title = "Arclet: Start all stopped", icon = "play",
	run = function(cx) arcSect.startAll(cx) end })
tern.command({ id = "connect_jira", title = "Tickets: Connect Jira…", icon = "lock",
	run = function(cx) tickets.setupJira(cx) end })
tern.command({ id = "connect_linear", title = "Tickets: Connect Linear…", icon = "lock",
	run = function(cx) tickets.setupLinear(cx) end })
tern.command({ id = "new_workspace", title = "Workspaces: New jj Workspace…", icon = "branch",
	run = function(cx)
		local row = wsSect.findRow(cx, nil)
		if not row or row.vcs ~= "jj" then return cx:toast("info", "This session's folder is not a jj repository") end
		cx:prompt({ placeholder = "Workspace name, or a ticket such as ENG-123", icon = "branch", action = "create" })
			:next(function(v, _, c)
				if c and v then wsSect.createWorkspace(c, row.id, v) end
			end)
	end })
tern.command({ id = "review_placement", title = "Remote: Choose where PR reviews run…", icon = "cloud",
	run = function(cx) require("./remote/placement").choosePlacer(cx) end })
-- ---- Carly -----------------------------------------------------------------

tern.carly.export("ticket_workspace", {
	sig = "ticket_workspace(ticket: string, session: string?) -> string",
	doc = "Create a jj workspace for a Jira or Linear ticket (like ENG-123) in the jj repository of the current Tern "
		.. "session, or of the session named `session`, open a session in it, and start the host's coding agent on the "
		.. "ticket. Returns once creation starts.",
}, function(ticket, ...)
	local session, cx = ...
	if type(session) ~= "string" then session, cx = nil, session end
	if type(ticket) ~= "string" then return "Give a ticket key such as ENG-123." end
	local key = tickets.keyOf(ticket)
	if not key then return "Give a ticket key such as ENG-123." end
	local row = wsSect.findRow(cx, session)
	if not row then return "No session named " .. tostring(session) .. "." end
	if row.vcs ~= "jj" then return "Session " .. row.name .. " is not in a jj repository." end
	wsSect.createWorkspace(cx, row.id, key)
	return "Creating jj workspace " .. key:lower() .. " from " .. row.name .. "; its session and agent open when it is ready."
end)

tern.carly.context(function()
	local names = wsSect.sessionNames()
	if #names == 0 then return nil end
	return "Arclets plugin: ticket_workspace(ticket, session?) makes a jj workspace and agent for a ticket. Sessions in jj repos: "
		.. table.concat(names, ", ")
end)

-- ---- Overrides -------------------------------------------------------------

for _, dir in { "right", "down" } do
	tern.override("split_" .. dir, function(cx)
		local own = rail.ours(cx)
		local focused = cx.session:focused()
		if not focused or not own[focused] then return false end
		local target = rail.firstContent(cx, cx.session:tab_of(focused), own)
		if not target then return false end
		local info = cx.session:pane(target)
		cx.layout:split(target, dir, { cwd = info and info.cwd ~= "" and info.cwd or nil })
		return true
	end)
end

-- ---- Chrome / status bar ---------------------------------------------------

tern.chrome.status(function()
	local waiting = wsSect.getWaiting()
	if waiting > 0 then
		return { { text = waiting .. " waiting", icon = "bell", tone = "accent", command = "plugin." .. PLUGIN .. ".attention" } }
	end
	return nil
end)

-- ---- Events ----------------------------------------------------------------

tern.on("window_start", function(cx)
	followAndDraw(cx)
	arcSect.autostart(cx)
end)
for _, name in { "focus", "tab_created", "tab_closed", "pane_created", "pane_closed", "session_ended" } do
	tern.on(name, function(_ev, cx) followAndDraw(cx) end)
end
local waitingShown = 0
for _, name in { "title", "cwd", "command_started", "command_finished", "agent_state", "agent_finished" } do
	tern.on(name, function(_ev, _cx)
		draw.redraw()
		local waiting = wsSect.getWaiting()
		if waiting ~= waitingShown then
			waitingShown = waiting
			pcall(tern.chrome.refresh)
		end
	end)
end
